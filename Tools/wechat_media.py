"""解析微信链接、文件、视频、语音、表情等消息的本地媒体信息与物理路径。

配合 wechat_image.ImageResolver 处理图片；本模块只读取本机微信数据，
不修改微信目录、不联网、不打印敏感字段（如语音 aeskey）。
"""

import os
import re
from pathlib import Path

import wechat_image

__all__ = ["MediaResolver", "find_local_file_paths", "resolve_video_paths"]

_HEX_32_RE = re.compile(r"^[0-9a-fA-F]{32}$")
_VIDEO_PREFIX_RE = re.compile(r"^([0-9a-fA-F]{32})(.*)$")


def _account_paths(account_path):
    return wechat_image._account_paths(account_path)


class MediaResolver:
    """为一条非文字消息解析本地物理路径与结构化媒体信息。"""

    def __init__(self, account_path, target_username, image_dir=None):
        if not isinstance(target_username, str) or not target_username or "\x00" in target_username:
            raise wechat_image.WechatImageError("target_username 无效")
        self.db_storage, self.account_root = _account_paths(account_path)
        self.target_username = target_username
        self._file_index = None
        self._video_index = None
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

    def resolve_app(self, info):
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

    def resolve_voice(self, info):
        base = {"kind": "voice"}
        if info.get("voiceformat") is not None:
            base["voice_format"] = str(info["voiceformat"])
        if info.get("voicelength") is not None:
            base["voice_duration_ms"] = info["voicelength"]
            base["voice_duration_seconds"] = round(info["voicelength"] / 1000.0, 1)
        if info.get("length") is not None:
            base["voice_size_bytes"] = info["length"]
        return base

    def resolve_emoji(self, info):
        base = {"kind": "emoji"}
        md5 = info.get("md5")
        if md5:
            base["emoji_md5"] = md5
        if info.get("len") is not None:
            base["emoji_size_bytes"] = info["len"]
        return base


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
