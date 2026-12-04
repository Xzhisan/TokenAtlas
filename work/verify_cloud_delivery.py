#!/usr/bin/env python3
"""Read-only verification of the physical phone's Cloud Documents receipt."""
import argparse
import base64
import hashlib
import json
import math
import os
from pathlib import Path
import re
import sys
import zipfile

CLOUD_CONTAINER = os.environ.get("TOKENATLAS_ICLOUD_CONTAINER", "iCloud." + os.environ.get("TOKENATLAS_BUNDLE_PREFIX", "org.example.TokenAtlas"))
DOCUMENTS = Path.home() / "Library/Mobile Documents" / CLOUD_CONTAINER.replace(".", "~") / "Documents"
SEED = "InitialAgentUsage.snapshots"
MAX_BYTES = 32 * 1024 * 1024


class Pending(Exception):
    pass


def timestamp(value):
    if type(value) not in (int, float) or not math.isfinite(value) or value <= 0:
        raise ValueError("无效的 Unix 快照时间")
    return value


def tokens(value):
    if type(value) is not int or not 0 <= value <= 2**63 - 1:
        raise ValueError("无效的累计 Token")
    return value


def latest(data):
    """Validate each TA1 record and get the newest (timestamp, lifetime) pair."""
    if not data or len(data) > MAX_BYTES:
        raise ValueError("快照归档为空或超出大小限制")
    records = {}
    for line in data.splitlines():
        marker, digest, payload = line.split(b" ", 2)
        if marker != b"TA1":
            raise ValueError("未知的快照格式")
        raw = base64.b64decode(payload, validate=True)
        if hashlib.sha256(raw).digest() != base64.b64decode(digest, validate=True):
            raise ValueError("TA1 记录未通过 SHA-256 校验")
        item = json.loads(raw)
        stamp, count = timestamp(item["updated"]), tokens(item["lifetime"])
        if stamp in records and records[stamp] != count:
            raise ValueError("同一快照时间记录了不同累计值")
        records[stamp] = count
    if not records or len(records) > 2:
        raise ValueError("归档应仅含当前、上一份快照")
    stamp = max(records)
    return stamp, records[stamp]


def read_baseline(path):
    if path.is_dir():
        path = path / SEED
    if path.suffix.lower() != ".ipa":
        return latest(path.read_bytes())[0]
    with zipfile.ZipFile(path) as ipa:
        seeds = [member for member in ipa.infolist()
                 if re.fullmatch(r"Payload/[^/]+\.app/" + re.escape(SEED), member.filename)]
        if len(seeds) != 1 or seeds[0].file_size > MAX_BYTES:
            raise ValueError("IPA 应含一个主 App 内置快照")
        return latest(ipa.read(seeds[0]))[0]


def identity(file):
    stat = file.stat()
    return stat.st_dev, stat.st_ino, stat.st_mtime_ns, stat.st_size


def check(receipt, archive, baseline, phone_version=None, phone_build=None, require_first_screen=False):
    try:
        before = identity(receipt), identity(archive)
        report = json.loads(receipt.read_bytes())
        raw = archive.read_bytes()
        after = identity(receipt), identity(archive)
    except FileNotFoundError:
        raise Pending("专属容器的快照或手机回执尚未到达") from None
    if before != after:
        raise Pending("读取过程中 iCloud 文件已更新，请重试")
    if report["source"] != "CloudDocuments":
        raise ValueError("回执来源并非 CloudDocuments")
    observed = timestamp(report["snapshotUpdated"])
    lifetime = tokens(report["lifetime"])
    read_at = timestamp(report["readAt"])
    digest = report["archiveSHA256"]
    if not isinstance(digest, str) or not re.fullmatch(r"[0-9a-f]{64}", digest):
        raise ValueError("回执的归档 SHA-256 格式有误")
    current, total = latest(raw)
    if hashlib.sha256(raw).hexdigest() != digest:
        if observed < current:
            raise Pending("Mac 已发布更新快照，等待与当前归档匹配的新回执")
        if observed > current:
            raise Pending("回执对应更新快照，等待 Mac 端 iCloud 归档到达")
        raise ValueError("时间相同但回执与当前归档的 SHA-256 不一致")
    if (observed, lifetime) != (current, total):
        raise ValueError("回执中的时间或累计 Token 与当前 TA1 记录不匹配")
    for key, requested in (("appVersion", phone_version), ("appBuild", phone_build)):
        value = report.get(key)
        if value is not None and (not isinstance(value, str) or not value.strip()):
            raise ValueError(f"回执 {key} 格式无效")
        if requested is not None and value != requested:
            raise Pending(f"等待手机 {key}={requested} 的回执，当前为 {value or '旧版未记录'}")
    screen_at = report.get("firstScreenAt")
    visible = report.get("firstScreenVisible")
    if screen_at is not None and (timestamp(screen_at) > read_at or visible is not True):
        raise ValueError("首屏可见时间或标记与读取回执不一致")
    if visible is True and screen_at is None:
        raise ValueError("首屏标记缺少可见时间")
    if require_first_screen and screen_at is None:
        raise Pending("等待同一手机进程在首屏可见后读取快照的回执")
    if baseline is not None and current <= read_baseline(baseline):
        raise Pending("回执对应的快照尚未晚于安装包内置基线")
    return {"status": "E2E_OK", "snapshotUpdated": current, "lifetime": total, "readAt": read_at,
            "appVersion": report.get("appVersion"), "appBuild": report.get("appBuild"), "firstScreenAt": screen_at,
            "archiveSHA256": digest, "newerThanBaseline": True if baseline is not None else None}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--receipt", type=Path, default=DOCUMENTS / "AgentUsage.receipt.json")
    parser.add_argument("--archive", type=Path, default=DOCUMENTS / "AgentUsage.snapshots")
    parser.add_argument("--baseline", type=Path, help="optional signed IPA, .app, or InitialAgentUsage.snapshots")
    parser.add_argument("--phone-version", help="require this CFBundleShortVersionString in the phone receipt")
    parser.add_argument("--phone-build", help="require this CFBundleVersion in the phone receipt")
    parser.add_argument("--require-first-screen", action="store_true", help="require a visible phone screen before the cloud read")
    args = parser.parse_args()
    try:
        result = check(args.receipt, args.archive, args.baseline, args.phone_version, args.phone_build, args.require_first_screen)
    except Pending as error:
        print(json.dumps({"status": "PENDING", "detail": str(error)}, ensure_ascii=False))
        return 2
    except (OSError, ValueError, TypeError, KeyError, OverflowError, zipfile.BadZipFile) as error:
        print(json.dumps({"status": "INVALID", "detail": str(error)}, ensure_ascii=False))
        return 1
    print(json.dumps(result))
    return 0


if __name__ == "__main__":
    sys.exit(main())
