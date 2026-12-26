"""解析微信链接、文件、视频、语音、表情等消息的本地媒体信息与物理路径。

配合 wechat_image.ImageResolver 处理图片；本模块只读取本机微信数据，
不修改微信目录、不联网、不打印敏感字段（如语音 aeskey）。
"""

import os
import re
import hashlib
import shutil
import subprocess
import tempfile
import wave
import io
from pathlib import Path

import wechat_image
import wechat_doc

__all__ = ["MediaResolver", "find_local_file_paths", "resolve_video_paths"]

_HEX_32_RE = re.compile(r"^[0-9a-fA-F]{32}$")
_VIDEO_PREFIX_RE = re.compile(r"^([0-9a-fA-F]{32})(.*)$")
_MEDIA_DB_RE = re.compile(r"media_(\d+)\.db$")
_whisper_model = None
_FILE_TEXT_PREVIEW_CHARS = 4000


def _account_paths(account_path):
    return wechat_image._account_paths(account_path)


class MediaResolver:
    """为一条非文字消息解析本地物理路径与结构化媒体信息。"""

    def __init__(self, account_path, target_username, image_dir=None,
                 keys=None, transcribe_voice=False):
        if not isinstance(target_username, str) or not target_username or "\x00" in target_username:
            raise wechat_image.WechatImageError("target_username 无效")
        self.db_storage, self.account_root = _account_paths(account_path)
        self.target_username = target_username
        self.keys = keys if isinstance(keys, dict) else {}
        self.output_dir = (
            Path(os.path.expanduser(os.fspath(image_dir))).absolute()
            if image_dir is not None else None
        )
        if self.output_dir is not None:
            try:
                common = os.path.commonpath(
                    [str(self.account_root.resolve()), str(self.output_dir.resolve())]
                )
            except ValueError:
                common = None
            if common == str(self.account_root.resolve()):
                raise wechat_image.WechatImageError(
                    "语音/图片输出目录不能位于微信账号数据目录内"
                )
        self.transcribe_voice = bool(transcribe_voice)
        self._file_index = None
        self._video_index = None
        self._media_dbs = None
        self.image_resolver = (
            wechat_image.ImageResolver(self.db_storage, target_username, image_dir)
            if image_dir is not None else None
        )

    def _ensure_file_index(self):
        if self._file_index is not None:
            return self._file_index
        index = {}
        root = self.account_root / "msg" / "file"
        if root.is_dir():
            for dirpath, dirnames, filenames in os.walk(root):
                dirnames[:] = [d for d in dirnames if not d.startswith(".")]
                for name in filenames:
                    if name.startswith("."):
                        continue
                    path = os.path.join(dirpath, name)
                    if os.path.islink(path) or not os.path.isfile(path):
                        continue
                    index.setdefault(name, []).append(path)
        for paths in index.values():
            paths.sort(key=lambda p: os.path.getmtime(p), reverse=True)
        self._file_index = index
        return index

    def _ensure_video_index(self):
        if self._video_index is not None:
            return self._video_index
        index = {}
        root = self.account_root / "msg" / "video"
        if root.is_dir():
            for dirpath, dirnames, filenames in os.walk(root):
                dirnames[:] = [d for d in dirnames if not d.startswith(".")]
                for name in filenames:
                    match = _VIDEO_PREFIX_RE.match(name)
                    if not match:
                        continue
                    md5 = match.group(1).lower()
                    entry = index.setdefault(md5, {"videos": [], "thumbs": []})
                    path = os.path.join(dirpath, name)
                    if os.path.islink(path) or not os.path.isfile(path):
                        continue
                    lower = name.lower()
                    if lower.endswith(".mp4"):
                        entry["videos"].append(path)
                    elif lower.endswith((".jpg", ".jpeg", ".png")):
                        entry["thumbs"].append(path)
        for entry in index.values():
            entry["videos"].sort(
                key=lambda p: _video_rank(os.path.basename(p))
            )
            entry["thumbs"].sort(
                key=lambda p: (
                    0 if os.path.basename(p).lower().endswith("_thumb.jpg") else 1,
                    os.path.basename(p),
                )
            )
        self._video_index = index
        return index

    def resolve_image(self, local_id=None, packed_info_data=None, content_text=None):
        if self.image_resolver is not None:
            return self.image_resolver.resolve(local_id, packed_info_data, content_text)
        md5 = (
            wechat_image.extract_md5_from_packed_info(packed_info_data)
            or wechat_image.extract_md5_from_packed_info(content_text)
        )
        base = {"kind": "image"}
        if not md5:
            base["image_error"] = "无法从图片消息解析文件 MD5"
            return base
        base["image_md5"] = md5
        dat_paths = wechat_image.find_image_dat_files(
            self.db_storage, self.target_username, md5
        )
        base["image_dat_paths"] = dat_paths
        if dat_paths:
            base["image_source_path"] = dat_paths[0]
        else:
            base["image_error"] = "未找到对应的图片 .dat 文件"
        return base

    def resolve_app(self, info, local_id=None):
        app_type = info.get("app_type")
        base = {"app_type": app_type}
        if app_type == 6:
            name = os.path.basename(info.get("title") or "")
            base.update({"kind": "file", "file_name": name})
            if info.get("total_len"):
                base["file_size"] = info["total_len"]
            if info.get("file_ext"):
                base["file_ext"] = info["file_ext"]
            if not name or name in (".", "..") or "/" in (info.get("title") or "") or "\\" in (info.get("title") or ""):
                base["file_error"] = "文件名无效，无法定位本地文件"
                return base
            paths = self._ensure_file_index().get(name, [])
            base["file_paths"] = list(paths)
            if paths:
                base["file_path"] = paths[0]
                base.update(self.resolve_file_document(paths[0], local_id))
            else:
                base["file_error"] = "未找到已下载的本地文件"
            return base
        if app_type == 57:
            base.update({
                "kind": "quote",
                "quote_title": info.get("title") or "",
                "quote_from": info.get("refer_label") or "",
                "quote_content": info.get("refer_content") or "",
            })
            return base
        if info.get("url") or app_type in (5, 33, 36, 44):
            base.update({
                "kind": "link",
                "link_title": info.get("title") or "",
                "link_url": info.get("url") or "",
            })
            return base
        base.update({
            "kind": "app",
            "link_title": info.get("title") or "",
            "link_url": info.get("url") or "",
        })
        return base

    def resolve_file_document(self, file_path, local_id=None):
        result = wechat_doc.extract_document(file_path)
        base = {"file_extraction_supported": bool(result.get("supported"))}
        if not result.get("supported"):
            return base
        if result.get("error"):
            base["file_extract_error"] = result["error"]
            return base
        text = result.get("text") or ""
        base["file_extractor"] = result.get("extractor", "")
        base["file_text_chars"] = len(text)
        base["file_text"] = text[:_FILE_TEXT_PREVIEW_CHARS]
        base["file_text_truncated"] = (
            len(text) > _FILE_TEXT_PREVIEW_CHARS or bool(result.get("truncated"))
        )
        if text and self.output_dir is not None:
            chat_hash = hashlib.md5(
                self.target_username.encode("utf-8")
            ).hexdigest()[:8]
            suffix = local_id if local_id is not None else hashlib.md5(
                os.path.basename(file_path).encode("utf-8")
            ).hexdigest()[:8]
            name = "doc_%s_%s.txt" % (chat_hash, suffix)
            base["file_text_path"] = self._write_audio(
                name, text.encode("utf-8")
            )
        return base

    def resolve_video(self, packed_info_data, info):
        md5 = wechat_image.extract_md5_from_packed_info(packed_info_data)
        base = {"kind": "video"}
        if info.get("length"):
            base["video_declared_size"] = info["length"]
        if info.get("playlength"):
            base["video_duration"] = info["playlength"]
        if not md5:
            base["video_error"] = "无法从视频消息解析文件 MD5"
            return base
        base["video_md5"] = md5
        path = self._ensure_video_index().get(md5, {})
        videos = list(path.get("videos", []))
        thumbs = list(path.get("thumbs", []))
        base["video_paths"] = videos
        base["video_thumb_paths"] = thumbs
        if videos:
            base["video_path"] = videos[0]
        if thumbs:
            base["video_thumb_path"] = thumbs[0]
        if not videos and not thumbs:
            base["video_error"] = "未找到对应的视频或缩略图文件"
        elif not videos:
            base["video_error"] = "未找到已下载的视频文件，仅有缩略图"
        return base

    def resolve_emoji(self, info):
        base = {"kind": "emoji"}
        md5 = info.get("md5")
        if md5:
            base["emoji_md5"] = md5
        if info.get("len") is not None:
            base["emoji_size_bytes"] = info["len"]
        return base

    def _ensure_media_dbs(self):
        if self._media_dbs is not None:
            return self._media_dbs
        message_dir = self.db_storage / "message"
        found = []
        if message_dir.is_dir():
            for entry in os.scandir(message_dir):
                if not _MEDIA_DB_RE.fullmatch(entry.name):
                    continue
                try:
                    if entry.is_symlink() or not entry.is_file(follow_symlinks=False):
                        continue
                except OSError:
                    continue
                found.append(Path(entry.path))
        found.sort(key=lambda p: int(_MEDIA_DB_RE.fullmatch(p.name).group(1)))
        self._media_dbs = found
        return found

    def _fetch_voice_data(self, local_id):
        from wechat_history import WechatHistoryError, _open_db

        if local_id is None:
            return None, "无法确定语音消息编号"
        last_error = None
        for db_path in self._ensure_media_dbs():
            try:
                rel = db_path.relative_to(self.db_storage).as_posix()
                with _open_db(db_path, self.db_storage, self.keys) as connection:
                    table = connection.execute(
                        "SELECT 1 FROM sqlite_master WHERE type='table' AND name='VoiceInfo'"
                    ).fetchone()
                    if table is None:
                        continue
                    name_table = connection.execute(
                        "SELECT 1 FROM sqlite_master WHERE type='table' AND name='Name2Id'"
                    ).fetchone()
                    if name_table is None:
                        continue
                    row = connection.execute(
                        """SELECT VoiceInfo.voice_data, VoiceInfo.create_time
                           FROM VoiceInfo
                           JOIN Name2Id ON Name2Id.rowid = VoiceInfo.chat_name_id
                           WHERE Name2Id.user_name = ? AND VoiceInfo.local_id = ?""",
                        (self.target_username, local_id),
                    ).fetchone()
            except WechatHistoryError as exc:
                message = str(exc)
                if "密钥" in message and "media_" in message:
                    message = (
                        "缺少语音数据库密钥：请运行 "
                        "python3 Tools/wechat_capture_keys.py --output private/all_keys.json "
                        "--wait-for message/media_0.db --timeout 45，"
                        "并在等待期间在微信中播放一条语音"
                    )
                last_error = message
                continue
            except Exception as exc:
                last_error = str(exc)
                continue
            if row and row[0]:
                return {
                    "data": bytes(row[0]),
                    "create_time": row[1],
                    "media_db": rel,
                }, None
        if last_error:
            return None, last_error
        return None, "未在 media_*.db 的 VoiceInfo 中找到该语音数据"

    def _write_audio(self, name, payload):
        if self.output_dir is None:
            raise wechat_image.WechatImageError("未设置语音输出目录")
        self.output_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
        os.chmod(self.output_dir, 0o700)
        output_path = self.output_dir / name
        fd, tmp_path = tempfile.mkstemp(
            prefix=name + ".", suffix=".tmp", dir=str(self.output_dir)
        )
        try:
            os.fchmod(fd, 0o600)
            with os.fdopen(fd, "wb") as stream:
                stream.write(payload)
            os.replace(tmp_path, output_path)
            os.chmod(output_path, 0o600)
        except BaseException:
            try:
                os.unlink(tmp_path)
            except OSError:
                pass
            raise
        return str(output_path)

    def _decode_silk_to_wav_bytes(self, data):
        try:
            import pysilk  # type: ignore
        except ImportError as exc:
            raise wechat_image.WechatImageError(
                "语音为 SILK 格式，解码需安装 pysilk（silk-python）："
                "python3 -m pip install --user silk-python"
            ) from exc
        silk_data = data[1:] if data[:1] == b"\x02" else data
        inp = io.BytesIO(silk_data)
        out = io.BytesIO()
        try:
            pysilk.decode(inp, out, 24000)
        except Exception as exc:
            raise wechat_image.WechatImageError("SILK 语音解码失败：%s" % exc) from exc
        pcm = out.getvalue()
        if not pcm:
            raise wechat_image.WechatImageError("SILK 语音解码结果为空")
        buf = io.BytesIO()
        with wave.open(buf, "wb") as wav:
            wav.setnchannels(1)
            wav.setsampwidth(2)
            wav.setframerate(24000)
            wav.writeframes(pcm)
        return buf.getvalue()

    def _ffmpeg_to_wav(self, raw_path, wav_name):
        ffmpeg = shutil.which("ffmpeg")
        if not ffmpeg:
            raise wechat_image.WechatImageError("未找到 ffmpeg，无法转码该语音格式")
        if self.output_dir is None:
            raise wechat_image.WechatImageError("未设置语音输出目录")
        self.output_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
        os.chmod(self.output_dir, 0o700)
        fd, tmp_path = tempfile.mkstemp(
            prefix=wav_name + ".", suffix=".tmp", dir=str(self.output_dir)
        )
        os.close(fd)
        try:
            result = subprocess.run(
                [
                    ffmpeg, "-y", "-loglevel", "error",
                    "-i", raw_path, "-ar", "24000", "-ac", "1", tmp_path,
                ],
                capture_output=True, text=True, timeout=60, check=False,
            )
            if result.returncode != 0 or os.path.getsize(tmp_path) <= 0:
                raise wechat_image.WechatImageError(
                    "ffmpeg 语音转码失败%s" % (
                        "：" + (result.stderr or "").strip()[-200:]
                        if result.stderr else ""
                    )
                )
            output_path = self.output_dir / wav_name
            os.chmod(tmp_path, 0o600)
            os.replace(tmp_path, output_path)
            os.chmod(output_path, 0o600)
            return str(output_path)
        except BaseException:
            try:
                os.unlink(tmp_path)
            except OSError:
                pass
            raise

    def _transcribe(self, audio_path):
        global _whisper_model
        try:
            import whisper  # type: ignore
        except ImportError as exc:
            raise wechat_image.WechatImageError(
                "语音转写需安装 openai-whisper："
                "python3 -m pip install --user openai-whisper"
            ) from exc
        if _whisper_model is None:
            _whisper_model = whisper.load_model("base")
        result = _whisper_model.transcribe(audio_path)
        return {
            "text": (result.get("text") or "").strip(),
            "language": result.get("language", "unknown"),
        }

    def resolve_voice(self, info, local_id=None, *, existing_text=""):
        base = {"kind": "voice"}
        if info.get("voiceformat") is not None:
            base["voice_format"] = str(info["voiceformat"])
        if info.get("voicelength") is not None:
            base["voice_duration_ms"] = info["voicelength"]
            base["voice_duration_seconds"] = round(info["voicelength"] / 1000.0, 1)
        if info.get("length") is not None:
            base["voice_size_bytes"] = info["length"]
        record, error = self._fetch_voice_data(local_id)
        if record is None:
            base["voice_error"] = error or "无法读取语音数据"
            return base
        data = record["data"]
        base["voice_media_db"] = record.get("media_db", "")
        if record.get("create_time") is not None:
            base["voice_create_time"] = record["create_time"]
        base["voice_data_size"] = len(data)
        if self.output_dir is None:
            base["voice_error"] = "未设置语音输出目录（请使用 --image-dir 或 --resolve-media）"
            return base
        chat_hash = hashlib.md5(
            self.target_username.encode("utf-8")
        ).hexdigest()[:8]
        stem = "voice_%s_%s" % (chat_hash, local_id)
        format_name, payload = _detect_audio_format(data)
        raw_ext = {
            "silk": "silk", "amr": "amr", "wav": "wav",
            "mp3": "mp3", "ogg": "ogg", "unknown": "bin",
        }.get(format_name, "bin")
        raw_path = self._write_audio(stem + "." + raw_ext, payload)
        base["voice_raw_path"] = raw_path
        base["voice_detected_format"] = format_name
        wav_name = stem + ".wav"
        if format_name == "wav":
            wav_path = self._write_audio(wav_name, payload)
            base["voice_path"] = wav_path
            base["voice_playable"] = True
            base["voice_decoder"] = "passthrough"
        elif format_name in ("amr", "mp3", "ogg"):
            try:
                wav_path = self._ffmpeg_to_wav(raw_path, wav_name)
                base["voice_path"] = wav_path
                base["voice_playable"] = True
                base["voice_decoder"] = "ffmpeg"
            except (wechat_image.WechatImageError, OSError,
                    subprocess.SubprocessError) as exc:
                base["voice_error"] = str(exc)
        elif format_name == "silk":
            try:
                wav_bytes = self._decode_silk_to_wav_bytes(data)
                wav_path = self._write_audio(wav_name, wav_bytes)
                base["voice_path"] = wav_path
                base["voice_playable"] = True
                base["voice_decoder"] = "pysilk"
            except wechat_image.WechatImageError as exc:
                base["voice_error"] = str(exc)
        else:
            base["voice_error"] = "无法识别语音数据格式"
        if base.get("voice_path") and self.transcribe_voice and not existing_text:
            try:
                result = self._transcribe(base["voice_path"])
                base["voice_text"] = result["text"]
                base["voice_language"] = result["language"]
            except Exception as exc:
                base["voice_transcribe_error"] = str(exc)
        return base


def _detect_audio_format(data):
    if data[:1] == b"\x02" and data[1:10].startswith(b"#!SILK"):
        return "silk", data[1:]
    if data.startswith(b"#!SILK"):
        return "silk", data
    if data.startswith(b"#!AMR"):
        return "amr", data
    if data.startswith(b"RIFF") and data[8:12] == b"WAVE":
        return "wav", data
    if data.startswith(b"OggS"):
        return "ogg", data
    if data.startswith(b"ID3") or data[:2] in (b"\xff\xfb", b"\xff\xf3"):
        return "mp3", data
    if data[:1] == b"\x02":
        return "silk", data[1:]
    return "unknown", data


def _video_rank(name):
    lower = name.lower()
    if lower.endswith("_raw.mp4"):
        return 2
    if lower.endswith(".mp4"):
        return 0 if len(name) == 36 else 1
    return 3


def find_local_file_paths(account_path, file_name):
    """按文件名在账号 msg/file 目录下查找已下载的普通文件。"""
    stubs = MediaResolver(account_path, "wxid_placeholder")._ensure_file_index()
    return stubs.get(file_name, [])


def resolve_video_paths(account_path, md5):
    if not isinstance(md5, str) or not _HEX_32_RE.fullmatch(md5):
        return [], []
    resolver = MediaResolver(account_path, "wxid_placeholder")
    entry = resolver._ensure_video_index().get(md5.lower(), {})
    return list(entry.get("videos", [])), list(entry.get("thumbs", []))
