"""Upload staged files and submit a task the same way the student site does."""
import subprocess
import tempfile
from pathlib import Path

import school_tasks as school
from task_records import published_grade

MAX_FILES = 10
MAX_ANSWER = 1000
MAX_BYTES = 300 * 1024 * 1024
# The student site only previews doc/docx/pdf, and treats jpg/png/zip/ppt/xls/txt as images or files.
SUPPORTED = {".doc", ".docx", ".pdf", ".jpg", ".jpeg", ".png", ".ppt", ".pptx",
             ".xls", ".xlsx", ".txt", ".zip", ".rar", ".mp3", ".m4a", ".mp4", ".mov"}
CONVERT = {".heic": ".jpg", ".heif": ".jpg", ".tiff": ".jpg", ".webp": ".jpg",
           ".bmp": ".jpg", ".gif": ".jpg"}


class SubmitError(school.SyncError):
    pass


def check(task_id, files, remark=""):
    if task_id is None or not str(task_id).strip():
        raise SubmitError("缺少任务编号，无法提交。")
    # Match the student site's textarea maxlength (UTF-16 code units).
    if not isinstance(remark, str) or len(remark.encode("utf-16-le")) > MAX_ANSWER * 2:
        raise SubmitError("校宝的文字回答不能超过 1000 字。")
    if not files and not remark.strip():
        raise SubmitError("请填写文字回答或添加附件。")
    if len(files) > MAX_FILES:
        raise SubmitError("学校最多接受 10 个附件。")
    for path in files:
        path = Path(path)
        if not path.is_file():
            raise SubmitError(f"找不到文件：{path.name}")
        if path.stat().st_size > MAX_BYTES:
            raise SubmitError(f"{path.name} 超过 300 MB，学校不接受。")


def convert(path, folder):
    """HEIC and other photo formats are not on the school's list, so send JPEG instead."""
    target = CONVERT.get(path.suffix.lower())
    if target is None:
        return path
    output = Path(folder) / (path.stem + target)
    result = subprocess.run(["/usr/bin/sips", "-s", "format", "jpeg", str(path), "--out", str(output)],
                            capture_output=True, check=False)
    if result.returncode != 0 or not output.is_file():
        raise SubmitError(f"无法把 {path.name} 转成 JPEG，请先导出为 PDF 再提交。")
    return output


def prepare(files, folder):
    prepared = []
    for index, path in enumerate(files):
        path = Path(path)
        suffix = path.suffix.lower()
        if suffix not in SUPPORTED and suffix not in CONVERT:
            raise SubmitError(f"学校不接受 {suffix or '无扩展名'} 文件，请转成 PDF 或图片。")
        # Photos from different formats can have identical stems.
        if suffix in CONVERT:
            destination = Path(folder) / str(index)
            destination.mkdir()
            path = convert(path, destination)
        prepared.append(path)
    return prepared


def ensure_ungraded(client, task_id, overwrite):
    detail = client.get("/api/LearningTask/GetDetail", learningTaskId=task_id)
    if not isinstance(detail, dict):
        raise SubmitError("无法核对作业评分状态，请刷新后重试。")
    if published_grade({}, detail) or str(detail.get("learningTaskState")) == "4":
        raise SubmitError("这项作业已评分，无法再次提交。")
    if detail.get("learningTaskState") is None and detail.get("isSynchroToMobiled") is None:
        raise SubmitError("无法核对作业评分状态，请刷新后重试。")
    stamp = detail.get("stuCommitTime")
    already_sent = str(detail.get("learningTaskState")) in ("3", "5") or (
        isinstance(stamp, str) and stamp.strip() and not stamp.startswith("0001-"))
    if already_sent and not overwrite:
        raise SubmitError("校宝已有提交记录。请先同步，核对原回答和附件后再确认覆盖。")


def submit(client, task_id, files, remark="", *, overwrite=False):
    """Upload every file, then call Save with the same payload the web page sends."""
    files = [Path(path) for path in files]
    check(task_id, files, remark)
    documents = []
    if files:
        with tempfile.TemporaryDirectory(prefix="sp-submit-") as folder:
            files = prepare(files, folder)
            ensure_ungraded(client, task_id, overwrite)
            for path in files:
                uploaded = client.upload("/api/LearningTask/UploadDocument", path)
                if not isinstance(uploaded, dict) or not str(uploaded.get("url") or "").strip():
                    raise SubmitError(f"校宝未返回 {path.name} 的附件地址，本次没有提交。")
                documents.append({
                    "id": 0,
                    "type": path.suffix.lower(),
                    "size": path.stat().st_size,
                    "name": path.name,
                    "url": uploaded["url"],
                    "pdfUrl": uploaded.get("pdfUrl") or "",
                })
    payload = {"learningTaskId": task_id, "remark": remark,
               "learningTaskStudentDocuments": documents}
    # A teacher can publish a grade while a large attachment is uploading.
    ensure_ungraded(client, task_id, overwrite)
    return school.unwrap(client._json_request("/api/LearningTask/Save", {}, body=payload))
