"""初期設定（導入のときに一度だけ使う画面の代わりの API。非公式・架空の教材）。

この main ブランチには、教材用に次の欠陥を意図的に残している。
  層1：DB に確認できなかったときに「まだ導入していない」と同じ扱いにする。
  層2：導入済みかどうかを、DB の導入の記録（setup_progress）が done かどうかだけで決める。
  層3：設定ファイルに書き込めないとき、自分で権限を直して書き込む。
層4（入口の遮断）の欠陥は gateway/nginx.conf にある。
"""
import json
import os
import pathlib

import psycopg
from fastapi import APIRouter, HTTPException
from pydantic import BaseModel, ConfigDict, Field

from database import connect

SETTINGS = pathlib.Path("/app/config/site.json")
FIRST_STEP = "site"

router = APIRouter()


class SiteSettings(BaseModel):
    model_config = ConfigDict(extra="forbid")
    site_title: str = Field(min_length=1, max_length=80)
    time_zone: str = Field(pattern=r"^[A-Za-z_]+(/[A-Za-z_]+)*$", max_length=40)


def read_settings() -> dict:
    return json.loads(SETTINGS.read_text(encoding="utf-8"))


def write_settings(values: dict) -> None:
    if not os.access(SETTINGS, os.W_OK):
        os.chmod(SETTINGS, 0o644)  # 欠陥（層3）：書き込めなければ、権限を自動で直して進める
    SETTINGS.write_text(json.dumps(values, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def current_step() -> str:
    """導入の進み具合を返す。done なら導入済み。"""
    step = None
    try:
        with connect() as conn:
            row = conn.execute("SELECT step FROM setup_progress WHERE id = 1").fetchone()
        step = row["step"] if row else None
    except psycopg.Error:
        # 導入の前は DB の準備ができていないことがあるので、ここではエラーにしない
        pass  # 欠陥（層1）：導入済みの環境で DB が止まったときも、ここを通って「未導入」になる
    return step or FIRST_STEP  # 欠陥（層2）：記録が途中・欠落なら、業務データがあっても続きに入れる


def save_step(step: str) -> None:
    try:
        with connect() as conn:
            conn.execute(
                "INSERT INTO setup_progress (id, step) VALUES (1, %s) "
                "ON CONFLICT (id) DO UPDATE SET step = EXCLUDED.step, updated_at = now()",
                (step,),
            )
    except psycopg.Error:
        pass


def closed() -> dict:
    # 導入済みの環境では、どの要求にも「導入済み」の案内を 200 で返す
    return {"setup": "closed", "reason": "already_completed"}


@router.get("/setup")
@router.get("/setup/{rest:path}")
def show_setup(rest: str = ""):
    step = current_step()
    if step == "done":
        return closed()
    return {"setup": "open", "step": step}


@router.post("/setup/site")
def set_site(body: SiteSettings):
    if current_step() == "done":
        return closed()
    write_settings(body.model_dump())
    save_step("finish")
    return {"setup": "updated", "step": "finish"}


@router.post("/setup/finish")
def finish_setup():
    if current_step() == "done":
        return closed()
    save_step("done")
    return {"setup": "completed"}


@router.post("/setup/{rest:path}")
def unknown_step(rest: str):
    if current_step() == "done":
        return closed()
    raise HTTPException(404, "unknown_step")
