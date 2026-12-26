"""Local voice messages. Never expose the packed metadata to the browser."""

import io
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import threading
import wave


def _fields(blob):
    """Read the flat protobuf fields used by the Mac voice record."""
    pos = 0

    def number():
        nonlocal pos
        value = 0
        for shift in range(0, 64, 7):
            byte = blob[pos]
            pos += 1
            value |= (byte & 127) << shift
            if byte < 128:
                return value
        raise ValueError()

    while pos < len(blob):
        field, wire = divmod(number(), 8)
        if field == 0 or wire not in (0, 1, 2, 5):
            raise ValueError()
        if wire == 0:
            yield field, number()
        else:
            width = number() if wire == 2 else (8 if wire == 1 else 4)
            if pos + width > len(blob):
                raise ValueError()
            if wire == 2:
                yield field, blob[pos : pos + width]
            pos += width


def native_text(packed):
    """Only accept the completed voice transcription (5 → status 2, text field 2)."""
    if not isinstance(packed, bytes) or not 0 < len(packed) <= 65536:
        return ""
    try:
        (record,) = [value for key, value in _fields(packed) if key == 5]
        if not isinstance(record, bytes):
            return ""
        data = dict(_fields(record))
        if data.get(1) != 2 or not isinstance(data.get(2), bytes):
            return ""
        text = data[2].decode("utf-8").strip()
    except (ValueError, IndexError):
        return ""
    if len(text) > 4000 or re.search(
        r"[\x00-\x08\x0b\x0c\x0e-\x1f]|<\??(?:xml|msg|voicemsg)\b|(?:aeskey|authkey|fileuploadtoken)\s*=",
        text,
        re.I,
    ):
        return ""
    return text


MAX_SECONDS = 65
_slot = threading.BoundedSemaphore(1)


class VoiceError(ValueError):
    """Actionable, safe to show on a local message card."""


def pcm16(data):
    """Convert a bounded voice clip to mono 16 kHz without following embedded URLs."""
    from wechat_media import _detect_audio_format

    kind, data = _detect_audio_format(data)
    if kind == "unknown" and data[4:8] == b"ftyp":
        kind = "mov"
    if kind not in ("amr", "mp3", "wav", "ogg", "mov"):
        raise VoiceError("不支持的语音格式")
    binary = shutil.which("ffmpeg") or "/opt/homebrew/bin/ffmpeg"
    try:
        proc = subprocess.run(
            [
                binary,
                "-v",
                "error",
                "-nostdin",
                "-max_alloc",
                "67108864",
                "-protocol_whitelist",
                "pipe",
                "-threads",
                "1",
                "-f",
                kind,
                "-i",
                "pipe:0",
                "-t",
                str(MAX_SECONDS + 1),
                "-map",
                "0:a:0",
                "-ac",
                "1",
                "-ar",
                "16000",
                "-f",
                "s16le",
                "pipe:1",
            ],
            input=data,
            capture_output=True,
            timeout=15,
        )
    except (OSError, subprocess.SubprocessError) as exc:
        raise VoiceError("无法运行本机 ffmpeg 语音转换") from exc
    if proc.returncode or not 3200 <= len(proc.stdout) <= MAX_SECONDS * 32000:
        raise VoiceError("语音损坏或长度超出 0.1 至 65 秒")
    return proc.stdout


def wav_bytes(pcm, rate=16000):
    out = io.BytesIO()
    with wave.open(out, "wb") as f:
        f.setnchannels(1)
        f.setsampwidth(2)
        f.setframerate(rate)
        f.writeframes(pcm)
    return out.getvalue()


def _sensevoice(pcm, folder):
    """SenseVoiceSmall ONNX frontend, 7 stacked frames with stride 6 and greedy CTC."""
    import kaldi_native_fbank as knf
    import numpy as np
    import onnxruntime as ort

    opts = knf.FbankOptions()
    opts.frame_opts.dither = 0
    opts.frame_opts.window_type = "hamming"
    opts.mel_opts.num_bins = 80
    features = knf.OnlineFbank(opts)
    features.accept_waveform(16000, np.frombuffer(pcm, "<i2").astype(np.float32).tolist())
    frames = np.stack([features.get_frame(i) for i in range(features.num_frames_ready)])
    indices = np.arange(0, len(frames), 6)[:, None] + np.arange(-3, 4)
    speech = frames[np.clip(indices, 0, len(frames) - 1)].reshape(1, -1, 560)
    options = ort.SessionOptions()
    options.intra_op_num_threads = 2
    model = ort.InferenceSession(str(folder / "model.onnx"), options, providers=["CPUExecutionProvider"])
    tokens = json.loads((folder / "tokens.json").read_text(encoding="utf-8"))
    inputs = dict(
        speech=speech,
        speech_lengths=np.array([speech.shape[1]], np.int32),
        language=np.array([0], np.int32),
        textnorm=np.array([14], np.int32),
    )
    scores, lengths = model.run(None, inputs)
    ids = scores[0, : lengths[0]].argmax(-1)
    parts = [tokens[t] for i, t in enumerate(ids) if t and (not i or t != ids[i - 1])]
    if "<|Speech|>" not in parts:
        return {"text": ""}
    text = "".join(p for p in parts if not p.startswith("<|")).replace("▁", " ").strip()
    language = parts[0][2:-2] if parts[0].startswith("<|") else "unknown"
    return dict(text=text, language=language, engine="SenseVoice")


def _offline(pcm):
    import importlib.util

    folder = Path.home() / "Library/Application Support/Shandianshuo/models/sensevoice-small"
    weights = Path.home() / ".cache/whisper/base.pt"
    if all((folder / name).is_file() for name in ("model.onnx", "tokens.json")) and all(
        importlib.util.find_spec(name) for name in ("kaldi_native_fbank", "onnxruntime", "numpy")
    ):
        return _sensevoice(pcm, folder)
    if weights.is_file() and importlib.util.find_spec("whisper"):
        import numpy as np
        import whisper

        samples = np.frombuffer(pcm, "<i2").astype(np.float32) / 32768
        result = whisper.load_model(str(weights), device="cpu").transcribe(
            samples, fp16=False, verbose=None
        )
        return dict(text=result["text"], language=result.get("language", "unknown"), engine="Whisper")
    return {"error": "本机未配好 SenseVoice 或 Whisper 离线模型"}


def recognize(data):
    """Run a single short-lived offline worker. No network, persistent model or audio files."""
    if not _slot.acquire(timeout=65):
        raise VoiceError("本机正在转写其他语音，请稍后重试")
    try:
        pcm = pcm16(data)
        proc = subprocess.run(
            [sys.executable, "-B", str(Path(__file__).resolve())],
            input=pcm,
            capture_output=True,
            timeout=60,
        )
        if proc.returncode:
            raise VoiceError("本机转写失败，请检查本地模型和依赖")
        result = json.loads(proc.stdout)
        if result.get("error"):
            raise VoiceError(result["error"])
        text = result.get("text", "").replace("\0", "").strip()
        if not text or len(text) > 4000:
            raise VoiceError("未识别到有效语音，请核对原音")
        return dict(result, text=text)
    except (OSError, subprocess.SubprocessError, json.JSONDecodeError) as exc:
        raise VoiceError("本机转写超时或不可用，请稍后重试") from exc
    finally:
        _slot.release()


if __name__ == "__main__":
    print(json.dumps(_offline(sys.stdin.buffer.read(MAX_SECONDS * 32000))))
