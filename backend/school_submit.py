"""Upload staged files and submit a task the same way the student site does."""
import subprocess
import tempfile
import time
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


def check(task_id, files, remark="", *, retained=0):
    if task_id is None or not str(task_id).strip():
        raise SubmitError("缺少任务编号，无法提交。")
    # Match the student site's textarea maxlength (UTF-16 code units).
    if not isinstance(remark, str) or len(remark.encode("utf-16-le")) > MAX_ANSWER * 2:
        raise SubmitError("校宝的文字回答不能超过 1000 字。")
    if not files and not retained and not remark.strip():
        raise SubmitError("请填写文字回答或添加附件。")
    if len(files) + retained > MAX_FILES:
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


class SaveUnconfirmed(SubmitError):
    """Transport failure after sending Save. Do not retry as part of login recovery."""


class SubmissionChanged(SubmitError):
    def __init__(self, record):
        super().__init__("校宝的提交记录已变化，已停止覆盖。请核对最新附件和文字后再提交。")
        self.receipt = record.receipt()


class SubmissionRecord:
    """Only GetDetail can supply reusable document references. Never fetch their contents."""
    def __init__(self, task_id, detail, checked_at=None):
        invalid = "校宝的提交记录不完整，已停止覆盖。请刷新提交记录后重试。"
        if not isinstance(detail, dict) or str(detail.get("id", task_id)) != str(task_id):
            raise SubmitError(invalid)
        state = str(detail.get("learningTaskState"))
        self.graded = state == "4" or bool(published_grade({}, detail))
        if str(detail.get("mode", 0)) == "1" or str(detail.get("sourceType")) == "2" or str(detail.get("finishState")) == "6":
            raise SubmitError("这项任务不支持在校宝提交文字或附件。")
        if not self.graded and state not in ("2", "3", "5"):
            raise SubmitError("无法核对作业评分状态，请刷新后重试。")
        stamp = detail.get("stuCommitTime") or ""
        raw = detail.get("learningTaskStudentDocuments", [])
        self.answer = detail.get("remark", "")
        if not isinstance(stamp, str) or not isinstance(raw, list) or not isinstance(self.answer, str):
            raise SubmitError(invalid)
        self.submitted = bool(state in ("3", "5") or raw or self.answer.strip()
                              or (stamp.strip() and not stamp.startswith("0001-")))
        if self.submitted and ("learningTaskStudentDocuments" not in detail or "remark" not in detail
                               or not (raw or self.answer.strip())):
            raise SubmitError(invalid)
        self.documents = {}
        for doc in raw:
            if not isinstance(doc, dict):
                raise SubmitError(invalid)
            key = str(doc.get("id", ""))
            if (not key.isdecimal() or not key.strip("0") or key in self.documents
                    or not all(isinstance(doc.get(k), str) and doc[k].strip() for k in ("name", "url", "type"))
                    or type(doc.get("size")) is not int or doc["size"] < 0
                    or not isinstance(doc.get("pdfUrl") or "", str)):
                raise SubmitError(invalid)
            self.documents[key] = {k: doc[k] for k in ("id", "name", "url", "type", "size", "pdfUrl") if k in doc}
        self.revision = school.fingerprint([str(task_id), state, stamp, self.answer, list(self.documents.values())])
        self.checked_at = time.time() if checked_at is None else checked_at

    def receipt(self):
        return {"submitted": self.submitted, "graded": self.graded, "revision": self.revision,
                "checked_at": self.checked_at, "answer": self.answer,
                "files": [{"id": key, "name": doc["name"], "size": doc["size"]}
                          for key, doc in self.documents.items()]}

    @classmethod
    def fetch(cls, client, task_id):
        return cls(task_id, client.get("/api/LearningTask/GetDetail", learningTaskId=task_id))

    def retained(self, revision, keep_ids):
        if self.graded:
            raise SubmitError("这项作业已评分，无法再次提交。")
        if self.submitted != (revision is not None) or (self.submitted and revision != self.revision):
            raise SubmissionChanged(self)
        if not self.submitted and keep_ids is None:
            return []
        if (not isinstance(keep_ids, list) or not all(isinstance(key, str) for key in keep_ids)
                or len(set(keep_ids)) != len(keep_ids) or not set(keep_ids) <= self.documents.keys()):
            raise SubmitError("保留的校宝附件与提交记录不符，请刷新后重新选择。")
        return [doc for key, doc in self.documents.items() if key in keep_ids]


def submit(client, task_id, files, remark="", *, revision=None, keep_ids=None):
    """Check a reviewed version, upload only new files, then recheck before the single Save."""
    files = [Path(path) for path in files]
    check(task_id, files, remark, retained=len(keep_ids) if isinstance(keep_ids, list) else 0)
    record = SubmissionRecord.fetch(client, task_id)
    retained = record.retained(revision, keep_ids)
    if record.submitted and not files and len(retained) == len(record.documents) and remark == record.answer:
        raise SubmitError("文字和附件均未修改，无需重新提交。")
    added = []
    if files:
        with tempfile.TemporaryDirectory(prefix="sp-submit-") as folder:
            for path in prepare(files, folder):
                uploaded = client.upload("/api/LearningTask/UploadDocument", path)
                if not isinstance(uploaded, dict) or not isinstance(uploaded.get("url"), str) or not uploaded["url"].strip():
                    raise SubmitError(f"校宝未返回 {path.name} 的附件地址，本次没有提交。")
                added.append({
                    "id": 0, "type": path.suffix.lower(), "size": path.stat().st_size,
                    "name": path.name, "url": uploaded["url"], "pdfUrl": uploaded.get("pdfUrl") or "",
                })
        # Grading and phone submissions can both race a long upload.
        retained = SubmissionRecord.fetch(client, task_id).retained(revision, keep_ids)
    payload = {"learningTaskId": task_id, "remark": remark,
               "learningTaskStudentDocuments": retained + added}
    try:
        response = client._json_request("/api/LearningTask/Save", {}, body=payload)
    except (school.SyncError, OSError) as exc:
        raise SaveUnconfirmed("未收到校宝保存结果，请先刷新提交记录，避免重复提交。") from exc
    if not isinstance(response, dict) or "state" not in response:
        raise SaveUnconfirmed("无法确认校宝保存结果，请先刷新提交记录，避免重复提交。")
    try:
        result = school.unwrap(response)
    except school.LoginRequired as exc:
        raise SaveUnconfirmed("登录已失效，请重新登录并核对提交记录。") from exc
    if result is False:
        raise SubmitError("校宝未接受这次提交，请刷新提交记录后核对。")
    return result
