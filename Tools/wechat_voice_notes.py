"""Account-local voice clips and text, keyed by the exact message identity."""

import base64
import binascii

import wechat_voice as voice

MAX_CLIP = 6 * 1024 * 1024


def migrate(db):
    db.execute("""CREATE TABLE IF NOT EXISTS voice_notes(
        session TEXT, ref TEXT, stamp INTEGER, sender TEXT,
        transcript TEXT DEFAULT '', engine TEXT DEFAULT '', audio BLOB,
        PRIMARY KEY(session,ref,stamp,sender))""")


def notes(db, session):
    return {
        (r["ref"], r["stamp"], r["sender"]): r
        for r in db.execute(
            "SELECT ref,stamp,sender,transcript,engine,audio IS NOT NULL AS imported FROM voice_notes WHERE session=?",
            (session,),
        )
    }


def apply(card, note):
    if note:
        if note["transcript"] and not card["detail"]:
            card.update(detail=note["transcript"], source=note["engine"] + " 转写 · 待核对")
        if note["imported"]:
            card["imported"] = True


def identity(model, session, ref, stamp=None):
    with model.attachments.lock:
        record = model.attachments.refs.get((session, ref))
    if not record or record["kind"] != "voice" or (stamp is not None and stamp != record["time"]):
        raise voice.VoiceError("语音消息已变化，请刷新会话")
    return session, ref, record["time"], record["sender"]


def playback(model, key):
    from wechat_console import connect

    with connect(model.data) as db:
        row = db.execute(
            "SELECT audio FROM voice_notes WHERE session=? AND ref=? AND stamp=? AND sender=?", key
        ).fetchone()
    if row and row[0]:
        return dict(payload=row[0], mime="audio/wav")
    return model.attachments.resolve(key[0], key[1], "voice")


def decode_import(data, duration):
    if not isinstance(data, str) or len(data) > MAX_CLIP * 4 // 3:
        raise voice.VoiceError("请选择 6 MB 以内的语音文件")
    try:
        raw = base64.b64decode(data, validate=True)
    except (ValueError, binascii.Error) as exc:
        raise voice.VoiceError("无效音频") from exc
    if raw.startswith((b"\x02#!SILK_V3", b"#!SILK_V3")):
        from wechat_media import MediaResolver
        from wechat_image import WechatImageError

        try:
            raw = MediaResolver._decode_silk_to_wav_bytes(raw)
        except WechatImageError as exc:
            raise voice.VoiceError("本机无法解码此 SILK 文件") from exc
    pcm = voice.pcm16(raw)
    if duration and abs(len(pcm) / 32000 - duration) > 1.0:
        raise voice.VoiceError("文件时长与原消息不符，请核对后再导入")
    return voice.wav_bytes(pcm)


def analyze(model, key):
    clip = playback(model, key)
    if "payload" not in clip:
        raise voice.VoiceError(clip.get("error") or "没有可用音频")
    return voice.recognize(clip["payload"])


def save_text(db, key, result):
    db.execute(
        """INSERT INTO voice_notes(session,ref,stamp,sender,transcript,engine)
        VALUES(?,?,?,?,?,?) ON CONFLICT(session,ref,stamp,sender)
        DO UPDATE SET transcript=excluded.transcript,engine=excluded.engine
        WHERE voice_notes.transcript=''""",
        (*key, result["text"], result["engine"]),
    )


def handle(model, session, ref, action, req):
    from wechat_console import connect

    key = identity(model, session, ref, req.get("time"))
    if action == "play":
        return playback(model, key)
    with model.attachments.lock:
        record = model.attachments.refs.get((session, ref))
    if not record or record.get("time") != key[2]:
        raise voice.VoiceError("请刷新语音消息")
    if action == "importvoice":
        wav = decode_import(req.get("audio"), record["duration"])
        with connect(model.data, True) as db:
            db.execute("BEGIN IMMEDIATE")
            if session in model.deleted or key != identity(model, session, ref):
                raise voice.VoiceError("会话已变化")
            if not db.execute(
                """INSERT INTO voice_notes(session,ref,stamp,sender,audio)
                    VALUES(?,?,?,?,?) ON CONFLICT(session,ref,stamp,sender) DO NOTHING""",
                (*key, wav),
            ).rowcount:
                raise voice.VoiceError("此消息已有本机记录，请刷新会话")
        return {"ok": True}

    if record["transcript"]:
        return {"text": record["transcript"], "engine": "微信"}
    with connect(model.data) as db:
        note = notes(db, session).get(key[1:])
    if note and note["transcript"]:
        return {"text": note["transcript"], "engine": note["engine"]}
    result = analyze(model, key)
    with connect(model.data, True) as db:
        db.execute("BEGIN IMMEDIATE")
        if session in model.deleted or key != identity(model, session, ref):
            raise voice.VoiceError("会话已变化")
        save_text(db, key, result)
    return result
