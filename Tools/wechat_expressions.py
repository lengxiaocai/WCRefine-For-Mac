"""Load inline faces from the installed WeChat Qt resource bundle, in memory only."""
from functools import lru_cache
from pathlib import Path
import struct
import xml.etree.ElementTree as ET
import zlib

BUNDLE = Path("/Applications/WeChat.app/Contents/Resources/emoji.rcc")
# The classic PNG names use a one-based number. New faces have a localized XML index.
CLASSIC = """
微笑 撇嘴 色 发呆 得意 流泪 害羞 闭嘴 睡 大哭
尴尬 发怒 调皮 呲牙 惊讶 难过 酷 囧 抓狂 吐
偷笑 可爱 白眼 傲慢 饥饿 困 惊恐 流汗 憨笑 悠闲
奋斗 咒骂 疑问 嘘 晕 疯了 衰 骷髅 敲打 再见
擦汗 抠鼻 鼓掌 糗大了 坏笑 左哼哼 右哼哼 哈欠 鄙视 委屈
快哭 阴险 亲亲 吓 可怜 菜刀 西瓜 啤酒 篮球 乒乓
咖啡 饭 猪头 玫瑰 凋谢 嘴唇 爱心 心碎 蛋糕 闪电
炸弹 刀 足球 瓢虫 便便 月亮 太阳 礼物 拥抱 强
弱 握手 胜利 抱拳 勾引 拳头 差劲 爱你 NO OK
爱情 飞吻 跳跳 发抖 怄火 转圈 磕头 回头 跳绳 投降
激动 乱舞 献吻 左太极 右太极
""".split()


def unpack(bundle):
    # Qt RCC v3 stores big-endian 22-byte nodes and length-prefixed UTF-16 names.
    magic, version, tree, data, names = struct.unpack_from(">4sIIII", bundle)
    if (magic != b"qres" or version != 3 or not 24 <= data < names < tree < len(bundle)
            or (len(bundle) - tree) % 22):
        return {}
    files = {}
    for pos in range(tree, len(bundle), 22):
        name_offset, flags, _, offset = struct.unpack_from(">IHII", bundle, pos)
        if flags not in (0, 1):
            continue
        p = names + name_offset
        length, = struct.unpack_from(">H", bundle, p)
        name = bundle[p+6:p+6+2*length].decode("utf-16-be")
        if not name.endswith(".png") and name != "newemoji-config.xml":
            continue
        p = data + offset
        size, = struct.unpack_from(">I", bundle, p)
        if size > 512*1024 or p + 4 + size > names:
            continue
        blob = bundle[p+4:p+4+size]
        if flags == 1:
            blob = zlib.decompressobj().decompress(blob[4:], 512*1024)
        files[name] = blob
    return files


def index(files):
    names = {"[" + label + "]": "expression_%d.png" % i for i, label in enumerate(CLASSIC, 1)}
    for alias, key in (("愉快", "可爱"), ("悠哉", "悠闲"),
                       ("大兵", "酷"), ("抠鼻屎", "抠鼻"), ("Dull", "发呆")):
        names["[" + alias + "]"] = names["[" + key + "]"]
    xml = files.get("newemoji-config.xml", b"<newemoji/>")
    for face in ET.fromstring(xml).findall("emoji"):
        filename = face.findtext("fileName")
        if filename in files:
            for tag in ("key", "cn-value", "qq-value", "en-value", "tw-value"):
                token = face.findtext(tag, "")
                if token.startswith("[") and token.endswith("]"):
                    names[token] = filename
    # Only expose known PNGs by a small numeric ID, never a path supplied by a client.
    images = {}
    tokens = {}
    for token, filename in names.items():
        if files.get(filename, b"").startswith(b"\x89PNG\r\n\x1a\n"):
            tokens[token] = images.setdefault(filename, len(images))
    return tokens, tuple(files[name] for name in images)


@lru_cache(maxsize=1)
def catalog():
    try:
        if BUNDLE.stat().st_size <= 8*1024*1024:
            return index(unpack(BUNDLE.read_bytes()))
    except (OSError, ValueError, struct.error, zlib.error, ET.ParseError):
        pass
    return {}, ()
