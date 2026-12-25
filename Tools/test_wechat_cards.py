"""Synthetic messages only. No network or real chat data."""
import hashlib
from pathlib import Path
import tempfile
import unittest
from unittest import mock

import wechat_cards as cards


def parse(kind, xml):
    return cards.describe(kind, 0, xml, None, 8, 100, "peer")


def app(typ, body):
    return parse(49, "<msg><appmsg><type>%d</type>%s</appmsg></msg>" % (typ,body))


class CardTests(unittest.TestCase):
    def test_quoted_media_and_secrets(self):
        card,_=app(57,"<title>反馈</title><refermsg><displayname>同事</displayname>"
                   "<type>3</type><content><![CDATA[<msg><img aeskey='SECRET'/></msg>]]></content></refermsg>")
        self.assertEqual(card["quote"],{"who":"同事","text":"图片"})
        self.assertNotIn("SECRET",str(card))
        c,_=app(2000,"<wcpayinfo><feedesc>10</feedesc><transferid>SECRET</transferid></wcpayinfo>")
        self.assertNotIn("SECRET",str(c))
        self.assertEqual(c["title"],"10")
        self.assertNotIn("url",app(2001,"<url>https://example.org</url>")[0])

    def test_cards(self):
        c,_=app(19,"<recorditem><![CDATA[<recordinfo><datalist><dataitem datatype='1'>"
                "<sourcename>同事</sourcename><datadesc>明天提交</datadesc></dataitem></datalist>"
                "</recordinfo>]]></recorditem>")
        self.assertEqual(c["items"][0]["text"],"明天提交")
        c,_=app(33,"<title>地图</title><sourcedisplayname>出行</sourcedisplayname>")
        self.assertEqual(c["source"],"出行")
        self.assertEqual(parse(42,'<msg nickname="测试名片"/>')[0]["title"],"测试名片")
        self.assertEqual(parse(48,'<msg><location x="30" y="120"/></msg>')[0]["coordinates"],"30.000000, 120.000000")
        self.assertEqual(parse(34,'<msg><voicemsg voicelength="3200"/></msg>')[0]["duration"],3.2)
        self.assertEqual(parse(43,'<msg><videomsg playlength="5"/></msg>')[0]["duration"],5)
        self.assertEqual(parse(10000,"群公告更新")[0]["title"],"群公告更新")
        self.assertEqual(app(62,"<title>拍了拍我</title>")[0]["label"],"拍一拍")
        for typ in cards.APP:
            self.assertEqual(app(typ,"")[0]["label"],cards.APP[typ])

    def test_safe_media(self):
        for url in ("javascript:evil","file:///tmp/path","https://name:pass@test.com","https://test.com/?aeskey=x"):
            self.assertFalse(cards.link(url))
        with mock.patch.object(cards.http.client,"HTTPSConnection") as conn:
            for url in ("https://127.0.0.1/","https://wx.qlogo.cn.invalid/","https://wx.qlogo.cn:444/path"):
                self.assertIsNone(cards.official_image(url,cards.AVATAR_HOSTS,100))
            conn.assert_not_called()
            response=conn.return_value.getresponse.return_value
            response.status=200
            response.read.return_value=b"GIF89atest"
            self.assertEqual(cards.official_image("https://wx.qlogo.cn/p",cards.AVATAR_HOSTS,50)["mime"],"image/gif")
            response.status=302
            self.assertIsNone(cards.official_image("https://wx.qlogo.cn/p",cards.AVATAR_HOSTS,50))

    def test_auto_sticker_validates_original_cdn_and_prefers_local(self):
        image = b"GIF89aexample"
        md5 = hashlib.md5(image).hexdigest()
        url = "http://vweixinf.tc.qq.com/110/20401/stodownload?filekey=demo"
        card, record = parse(47, f'<msg><emoji md5="{md5}" cdnurl="{url}"/></msg>')
        self.assertNotIn("filekey", str(card))
        at = cards.Attachments(Path("/fixture/db_storage"), None)
        at.remember("group", "ref", record)
        with mock.patch.object(cards.http.client, "HTTPConnection") as client:
            response = client.return_value.getresponse.return_value
            response.status = 200
            response.read.return_value = image
            with mock.patch.object(cards, "sticker", return_value=(image, "image/gif")):
                self.assertEqual(at.resolve("group", "ref", "sticker")["payload"], image)
                client.assert_not_called()
            self.assertEqual(at.resolve("group", "ref", "sticker")["payload"], image)
            self.assertIn("error", at.resolve("other", "ref", "sticker"))
            at.remember("group", "own", dict(kind="emoji", md5=md5))
            self.assertEqual(at.resolve("group", "own", "sticker")["payload"], image)
            response.read.return_value = b"GIF89adifferent"
            self.assertIn("error", at.resolve("group", "ref", "sticker"))
            response.status = 302
            self.assertIn("error", at.resolve("group", "ref", "sticker"))
            client.reset_mock()
            with mock.patch.object(cards.http.client, "HTTPSConnection") as tls:
                tls.return_value.getresponse.return_value.status = 404
                for item in [url.replace("http:", "https:"), url.replace("stodownload", "other"),
                             url.replace("tc.qq.com", "example.org")]:
                    self.assertIsNone(cards.official_image(item, cards.STICKER_HOSTS, 1024, sticker_md5=md5))
                client.assert_not_called()

    def test_file_integrity_and_session_scope(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d)
            (root/"db_storage").mkdir()
            folder=root/"msg/file/2026-12"
            folder.mkdir(parents=True)
            path=folder/"demo.txt"
            path.write_bytes(b"example")
            at=cards.Attachments(root/"db_storage",root/"keys.json")
            ref="message_0.db#42"
            record=dict(kind="file",name="demo.txt",size=7,md5=hashlib.md5(b"example").hexdigest())
            at.remember("a",ref,record)
            self.assertEqual(at.resolve("a",ref,"document")["text"],"example")
            self.assertIn("error",at.resolve("b",ref,"download"))
            path.write_bytes(b"changed")
            self.assertIn("error",at.resolve("a",ref,"download"))
            self.assertIsNone(at.file(dict(record,name="../../demo.txt")))

    def test_voice_uses_correct_chat(self):
        at=cards.Attachments(Path("/fixture/db_storage"),None)
        at.remember("peer","ref",dict(kind="voice",i=8,time=100))
        with mock.patch.object(cards,"load_keys",return_value={}), mock.patch.object(
                cards.media.MediaResolver,"_fetch_voice_data",
                return_value=({"data":b"RIFF0000WAVE","create_time":100},None)),mock.patch.object(
                cards.media,"_account_paths",return_value=(Path("/fixture/db_storage"), Path("/fixture"))):
            self.assertEqual(at.resolve("peer","ref","voice")["mime"],"audio/wav")
            self.assertIn("error",at.resolve("another","ref","voice"))
