"""Local voice messages. Never expose the packed metadata to the browser."""

import re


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
        text, re.I,
    ):
        return ""
    return text
