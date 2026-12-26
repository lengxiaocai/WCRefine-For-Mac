"""Render a bounded, public subset of WeChat fields. Never return raw XML or media credentials."""
from collections import OrderedDict
import hashlib
import http.client
from pathlib import Path
import re
import threading
from urllib.parse import urlsplit
import xml.etree.ElementTree as ET

import wechat_doc
import wechat_voice
import wechat_history as history
import wechat_image as images
import wechat_media as media
from wechat_sqlcipher import load_keys

LABEL = {3:"图片",34:"语音",37:"好友验证",40:"好友推荐",42:"名片",43:"视频",47:"表情",
         48:"位置",49:"分享",50:"通话",51:"同步通知",52:"通话通知",53:"通话邀请",62:"短视频",
         66:"企业微信名片",10000:"系统消息",10002:"撤回消息"}
APP = {1:"分享",2:"图片分享",3:"音乐分享",4:"视频分享",5:"链接",6:"文件",8:"表情",17:"实时位置",
       19:"合并转发",24:"笔记",33:"小程序",36:"小程序",44:"小程序",47:"应用通知",50:"视频号名片",
       51:"视频号",53:"接龙",57:"引用",62:"拍一拍",63:"直播",68:"应用分享",74:"文件传输",
       2000:"转账",2001:"红包",2002:"收款",2003:"群收款"}
HEX = re.compile(r"[0-9a-f]{32}")
FORMATS = {"jpg":"image/jpeg","png":"image/png","gif":"image/gif","webp":"image/webp","bmp":"image/bmp"}
MAX_XML = 2_000_000


AVATAR_HOSTS = {"wx.qlogo.cn","wework.qpic.cn","mmhead.c2c.wechat.com","mmhead.hk.wechat.com"}
STICKER_HOSTS = {"vweixinf.tc.qq.com","wxapp.tc.qq.com"}


def official_image(value, hosts, limit, *, sticker_md5=""):
    """Use only approved image hosts. Never send cookies or follow redirects."""
    try:
        u=urlsplit(link(value))
        if u.hostname not in hosts or u.port not in (None,80,443) or not u.path.startswith("/"):
            return None
        # Some original WeChat sticker URLs are HTTP-only. Limit this to the
        # exact CDN download endpoint and require a matching message digest.
        legacy = (u.scheme == "http" and u.hostname == "vweixinf.tc.qq.com"
                  and u.port in (None, 80) and re.fullmatch(r"/[0-9]+/[0-9]+/stodownload", u.path)
                  and digest(sticker_md5))
        transport = http.client.HTTPConnection if legacy else http.client.HTTPSConnection
        client=transport(u.hostname,timeout=4)
        try:
            client.request("GET",u.path+("?"+u.query if u.query else ""),headers={"Accept":"image/*"})
            res=client.getresponse()
            if res.status!=200:
                return None
            payload=res.read(limit+1)
            if legacy and hashlib.md5(payload).hexdigest() != sticker_md5:
                return None
            fmt=images._detect_format(payload)
            if fmt in FORMATS and len(payload)<=limit:
                return {"payload":payload,"mime":FORMATS[fmt]}
        finally:
            client.close()
    except (ValueError,OSError,http.client.HTTPException,UnicodeError):
        return None
    return None


def safe_text(text, size=800):
    text = (text or "").strip()
    if re.search(r"<\??(?:xml|msg|appmsg|emoji|img|sysmsg|voicemsg|videomsg|location)\b|"
                 r"(?:aeskey|authkey|cdnattachurl|fileuploadtoken)\s*=",text,re.I):
        return ""
    return text[:size]


def number(value):
    return int(value) if value and re.fullmatch(r"[0-9]{1,16}",value) else 0


def digest(value):
    value = (value or "").lower()
    return value if HEX.fullmatch(value) else ""


def link(text):
    if len(text)>4096 or re.search(r"[\s\\\x00-\x1f]|(?:aeskey|authkey|fileuploadtoken)=",text,re.I):
        return ""
    try:
        p = urlsplit(text)
        if p.scheme in ("http","https") and p.hostname and not p.username and not p.password:
            return text
    except ValueError:
        pass
    return ""


def xml(text):
    if not text or len(text)>MAX_XML or re.search(r"<!DOCTYPE|<!ENTITY",text,re.I):
        return None
    try:
        return ET.fromstring(text.strip())
    except (ET.ParseError,ValueError):
        return None


def node(root, name):
    return root if root.tag==name else root.find(".//"+name)


def quoted(ref):
    if ref is None:
        return {}
    kind = number(ref.findtext("type"))
    text = ref.findtext("content") or ""
    value = safe_text(text,360) if kind in (0,1) else ""
    if kind==49:
        item=xml(text)
        a=node(item,"appmsg") if item is not None else None
        if a is not None:
            value=safe_text(a.findtext("title"),300) or APP.get(number(a.findtext("type")),"分享")
    return dict(who=safe_text(ref.findtext("displayname"),80) or "原消息",
                text=value or LABEL.get(kind,"原消息暂不可用"))


def records(a):
    record=xml(a.findtext("recorditem") or "")
    if record is None:
        return []
    items=[]
    kinds={1:"文字",2:"图片",3:"语音",4:"视频",5:"链接",6:"位置",7:"音乐分享",8:"文件",
           14:"合并转发",16:"名片",17:"聊天记录",19:"小程序"}
    for item in record.iter("dataitem"):
        kind=number(item.get("datatype"))
        value=safe_text(item.findtext("datadesc"),600) or safe_text(item.findtext("datatitle"),240)
        items.append(dict(who=safe_text(item.findtext("sourcename"),100),
                          time=safe_text(item.findtext("sourcetime"),48),
                          text=value or "["+kinds.get(kind,"附件")+"]"))
        if len(items)>=100:
            break
    return items


def describe(kind, subtype, raw, packed, local_id, created, sender):
    """Return (display fields, private lookup metadata)."""
    label=LABEL.get(kind,"其他消息")
    c={"label":label,"title":"","detail":""}
    private={}
    text=raw.strip()
    if sender and text.startswith(sender+":\n"):
        text=text[len(sender)+2:]
    if ":\n<" in text and not text.startswith("<"):
        text=text.split(":\n",1)[1]
    root=xml(text)
    if kind in (10000,10002):
        if root is None:
            c["title"]=safe_text(text,1000) if not text.startswith("<") else ""
        else:
            c["title"]=next((safe_text(root.findtext(".//"+tag)) for tag in
                             ("replacemsg","plain","template","content","title","text")
                             if safe_text(root.findtext(".//"+tag))),"")
            for item in root.findall(".//link_list/link"):
                name=item.get("name","")
                values=[safe_text(n.text,60) for n in item.iter("nickname") if n.text]
                if name and values:
                    c["title"]=c["title"].replace("$"+name+"$","、".join(values[:20]))
        return c,private
    if kind==50:
        c["title"]=(history._format_voip_message_text(text) or "").replace("[通话]","").strip()
        return c,private
    if kind==34:
        v=history._parse_voice_message_info(text)
        c["duration"]=round(v.get("voicelength",0)/1000,1)
        c["action"]="voice"
        transcript=wechat_voice.native_text(packed)
        if transcript:
            c.update(detail=transcript,source="微信转写 · 待核对")
        private=dict(kind="voice",i=local_id,time=created,sender=sender,transcript=transcript,duration=c["duration"])
    if kind in (43,62):
        info=history._parse_video_message_info(text)
        c.update(action="video",duration=info.get("playlength",0),size=info.get("length",0))
        private=dict(kind="video",md5=images.extract_md5_from_packed_info(packed))
    if root is None:
        if not text.startswith("<"):
            c["title"]=safe_text(text)
        if kind==49:
            c["label"]=APP.get(subtype,label)
        return c,private
    if kind in (42,66,37,40):
        c["title"]=safe_text(root.get("nickname") or root.get("fromnickname"))
        c["detail"]=" · ".join(filter(None,[safe_text(root.get(k),80) for k in ("province","city","alias","sign","content")]))
    elif kind==48:
        loc=node(root,"location")
        if loc is not None:
            c["title"]=safe_text(loc.get("poiname")) or safe_text(loc.get("cityname"))
            c["detail"]=safe_text(loc.get("label"))
            try:
                lat,lon=float(loc.get("x","")),float(loc.get("y",""))
                if -90<=lat<=90 and -180<=lon<=180:
                    c["coordinates"]="%.6f, %.6f"%(lat,lon)
            except ValueError:
                pass
    elif kind==47:
        emoji=node(root,"emoji")
        if emoji is not None:
            c["title"]=safe_text(emoji.get("attachedtext"),80) or safe_text(emoji.get("desc"),80)
            if c["title"].startswith(("{","<")):
                c["title"]=""
            c["action"]="emoji"
            urls = [link(emoji.get(k) or "") for k in ("cdnurl","thumburl")]
            urls = [url for url in urls if url and urlsplit(url).hostname in STICKER_HOSTS]
            c["remote"]=bool(urls)
            private=dict(kind="emoji",md5=digest(emoji.get("md5")),key=digest(emoji.get("aeskey")),urls=urls)
    elif kind==49:
        a=node(root,"appmsg")
        if a is None:
            return c,private
        typ=number(a.findtext("type")) or subtype
        c.update(label=APP.get(typ,"应用消息"),title=safe_text(a.findtext("title"),2000),
                 detail=safe_text(a.findtext("des"),1200))
        if typ in (1,2,3,4,5,33,36,44,47,50,51,63,68):
            c["url"]=link(a.findtext("url") or "")
            c["source"]=safe_text(a.findtext("sourcedisplayname") or root.findtext(".//appinfo/appname"),80)
        if typ==57:
            ref=a.find("refermsg")
            c["quote"]=quoted(ref)
            if ref is not None and ref.findtext("type") in ("3","43","62"):
                # The quoted XML digest is not the local image filename.
                key=ref.findtext("svrid") or ""
                private=dict(kind="quoted_media",media_kind=int(ref.findtext("type")),server_id=key if re.fullmatch(r"[1-9][0-9]{0,18}",key) else "")
        elif typ in (6,74):
            name=c["title"]
            c.update(size=number(a.findtext("appattach/totallen")),action="file")
            private=dict(kind="file",name=name,size=c["size"],md5=digest(a.findtext("md5") or a.findtext("appattach/md5")))
        elif typ==8:
            c["action"]="emoji"
            private=dict(kind="emoji",md5=digest(a.findtext("appattach/emoticonmd5")),key="")
        elif typ in (19,24):
            c["items"]=records(a)
        elif typ in (51,63):
            prefix="finderFeed/" if typ==51 else "finderLive/"
            c["source"]=safe_text(a.findtext(prefix+"nickname"),80) or c.get("source","")
            c["detail"]=safe_text(a.findtext(prefix+"desc")) or c["detail"]
            c["duration"]=number(a.findtext(prefix+"mediaList/media/videoPlayDuration"))
        elif typ==2000:
            c["title"]=safe_text(a.findtext("wcpayinfo/feedesc"),40) or c["title"]
            c["detail"]=safe_text(a.findtext("wcpayinfo/pay_memo")) or c["detail"]
        elif typ==2001:
            c["title"]=safe_text(a.findtext("wcpayinfo/receivertitle")) or c["title"]
            c["detail"]=safe_text(a.findtext("wcpayinfo/receiverdes"))
        elif typ==47:
            c["detail"]=safe_text(a.findtext("content"))
    if c["title"]==c["detail"]:
        c["detail"]=""
    return c,private


def searchable(c):
    q=c.get("quote") or {}
    return " ".join(filter(None,["["+c["label"]+"]",c["title"],c["detail"],c.get("source"),
                                 q.get("who"),q.get("text"),c.get("url")]))


def allowed(path, base, limit=None):
    return (path.is_file() and not path.is_symlink() and base.resolve() in path.resolve().parents
            and 0<path.stat().st_size<=(limit or 2**63))


def sticker(root, record):
    md5=record.get("md5")
    if not md5:
        return None
    stores=root/"business/emoticon"
    candidates=[stores/"Persist"/md5[:2]/md5,stores/"PersistStore"/md5[:2]/md5]
    candidates.extend((root/"cache").glob("????-??/Emoticon/"+md5[:2]+"/"+md5))
    candidates.append(stores/"Thumb"/md5[:2]/(md5+".thumb"))
    for path in candidates:
        if not allowed(path,root,12*1024*1024):
            continue
        raw=path.read_bytes()
        fmt=images._detect_format(raw)
        if fmt not in FORMATS and record.get("key") and len(raw)%16==0:
            # Same supplied attachment key and format as WCREmoticonSave.
            try:
                from Crypto.Cipher import AES
                from Crypto.Util.Padding import unpad
                key=bytes.fromhex(record["key"])
                raw=unpad(AES.new(key,AES.MODE_CBC,iv=key).decrypt(raw),16)
                fmt=images._detect_format(raw)
            except (ImportError,ValueError):
                continue
        if fmt in FORMATS:
            return raw,FORMATS[fmt]
    return None


class Attachments:
    def __init__(self, db, keys_file):
        self.db=db
        self.root=db.parent
        self.keys_file=keys_file
        self.refs=OrderedDict()
        self.stickers=OrderedDict()
        self.lock=threading.Lock()

    def remember(self,session,ref,record):
        if not record:
            return
        with self.lock:
            key=(session,ref)
            if record.get("kind") == "emoji" and record.get("md5") and record.get("urls"):
                self.stickers[record["md5"]] = record
                self.stickers.move_to_end(record["md5"])
                if len(self.stickers) > 1000:
                    self.stickers.popitem(last=False)
            self.refs[key]=record
            self.refs.move_to_end(key)
            if len(self.refs)>12000:
                self.refs.popitem(last=False)

    def file(self,r):
        name=r["name"]
        if not name or name in (".","..") or "/" in name or "\\" in name or "\x00" in name:
            return None
        if not r["md5"]:
            return None
        for found in media.find_local_file_paths(self.root,name):
            path=Path(found)
            if not allowed(path,self.root/"msg/file") or (r["size"] and path.stat().st_size!=r["size"]):
                continue
            checksum=hashlib.md5()
            with path.open("rb") as f:
                for chunk in iter(lambda:f.read(1024*1024),b""):
                    checksum.update(chunk)
            if checksum.hexdigest()==r["md5"]:
                return path
        return None

    def resolve(self,session,ref,mode):
        with self.lock:
            r=self.refs.get((session,ref))
            if r and r["kind"] == "emoji" and not r.get("urls"):
                r = self.stickers.get(r.get("md5"), r)
        if not r:
            return {"error":"附件索引已失效，请重新搜索此消息"}
        kind=r["kind"]
        if kind=="video" and mode in ("poster","video"):
            videos,thumbs=media.resolve_video_paths(self.db,r["md5"])
            for item in (thumbs if mode=="poster" else videos):
                path=Path(item)
                if allowed(path,self.root/"msg/video"):
                    mime=("image/png" if path.suffix.lower()==".png" else "image/jpeg") if mode=="poster" else "video/mp4"
                    return {"path":path,"mime":mime}
            return {"error":"本机尚无视频封面" if mode=="poster" else "本机没有完整视频，请在微信中下载后重试"}
        if kind == "emoji" and mode in ("emoji", "remote-sticker", "sticker"):
            if mode != "remote-sticker":
                result = sticker(self.root, r)
                if result:
                    return {"payload": result[0], "mime": result[1]}
            if mode != "emoji" and r.get("urls"):
                for url in r["urls"]:
                    result = official_image(url, STICKER_HOSTS, 8*1024*1024, sticker_md5=r.get("md5", ""))
                    if result:
                        return result
                return {"error":"微信官方表情暂不可用或链接已过期"}
            return {"error":"本机暂未同步可显示的表情，且没有下载地址"}
        if kind=="file" and mode in ("download","document"):
            path=self.file(r)
            if not path:
                return {"error":"本机未找到内容匹配的文件，请在微信中下载后重试"}
            if mode=="document":
                doc=wechat_doc.extract_document(str(path))
                if doc.get("text"):
                    return {"text":doc["text"][:32000],"more":len(doc["text"])>32000 or bool(doc.get("truncated"))}
                return {"error":"此文件暂不支持文字预览，可另存后查看"}
            return {"path":path,"mime":"application/octet-stream"}
        if kind==mode=="voice":
            resolver=media.MediaResolver(self.db,session,keys=load_keys(self.keys_file))
            record,err=resolver._fetch_voice_data(r["i"],r["time"])
            if not record:
                return {"error":"当前无法读取原语音，微信已有转写仍可查看"}
            if record.get("create_time") and record["create_time"]!=r["time"]:
                return {"error":"语音记录时间不匹配"}
            fmt,raw=media._detect_audio_format(record["data"])
            if fmt=="silk":
                try:
                    raw=resolver._decode_silk_to_wav_bytes(raw)
                    fmt="wav"
                except images.WechatImageError:
                    return {"error":"本机缺少可用的 SILK 解码器"}
            if fmt=="amr":
                try:
                    raw=wechat_voice.wav_bytes(wechat_voice.pcm16(raw))
                    fmt="wav"
                except wechat_voice.VoiceError as exc:
                    return {"error":str(exc)}
            mime={"wav":"audio/wav","mp3":"audio/mpeg","ogg":"audio/ogg"}.get(fmt)
            if mime:
                return {"payload":raw,"mime":mime}
            return {"error":"当前浏览器无法播放此语音格式"}
        return {"error":"附件类型不匹配"}
