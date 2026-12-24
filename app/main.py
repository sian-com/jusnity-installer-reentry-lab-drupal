"""架空の備品貸出システム（非公式・架空データの教材）。"""
import datetime

import psycopg
from fastapi import Depends, FastAPI, HTTPException, Request
from fastapi.responses import JSONResponse
from pydantic import BaseModel, ConfigDict

import setup
from database import connect
from identity import current_user

app = FastAPI(docs_url=None, redoc_url=None, openapi_url=None)
app.include_router(setup.router)


@app.exception_handler(psycopg.Error)
def database_error(_request: Request, _exc: psycopg.Error):
    return JSONResponse({"detail": "database_unavailable"}, status_code=503)


class LoanIn(BaseModel):
    model_config = ConfigDict(extra="forbid")
    equipment_id: int
    due_on: datetime.date


@app.get("/ready")
def ready():
    try:
        with connect() as conn:
            conn.execute("SELECT 1")
        database = "ok"
    except psycopg.Error:
        database = "unavailable"
    return {"service": "jusnity-setup-guard-lab", "seed": "setup-guard-v1", "database": database}


@app.get("/api/site")
def site():
    return setup.read_settings()


@app.get("/help/setup")
def help_setup():
    return {"title": "はじめての方へ", "body": "利用者ごとのトークンを受け取ったら、備品の一覧から借りたいものを選んでください。"}


@app.get("/api/equipment")
def equipment(_user: str = Depends(current_user)):
    with connect() as conn:
        rows = conn.execute(
            "SELECT e.id, e.name, NOT EXISTS (SELECT 1 FROM loans l WHERE l.equipment_id = e.id AND l.returned_at IS NULL) AS available "
            "FROM equipment e ORDER BY e.id"
        ).fetchall()
    return {"items": rows}


@app.get("/api/loans")
def loans(user: str = Depends(current_user)):
    with connect() as conn:
        rows = conn.execute(
            "SELECT id, equipment_id, borrower, due_on FROM loans "
            "WHERE returned_at IS NULL AND (%s = 'operator' OR borrower = %s) ORDER BY id",
            (user, user),
        ).fetchall()
    return {"items": rows}


@app.post("/api/loans", status_code=201)
def borrow(body: LoanIn, user: str = Depends(current_user)):
    if user == "operator":
        raise HTTPException(403, "forbidden")
    with connect() as conn:
        if conn.execute("SELECT 1 FROM equipment WHERE id = %s FOR UPDATE", (body.equipment_id,)).fetchone() is None:
            raise HTTPException(404, "not_found")
        if conn.execute("SELECT 1 FROM loans WHERE equipment_id = %s AND returned_at IS NULL", (body.equipment_id,)).fetchone():
            raise HTTPException(409, "already_lent")
        row = conn.execute(
            "INSERT INTO loans (equipment_id, borrower, due_on) VALUES (%s, %s, %s) RETURNING id",
            (body.equipment_id, user, body.due_on),
        ).fetchone()
    return row


@app.post("/api/loans/{loan_id}/return")
def give_back(loan_id: int, user: str = Depends(current_user)):
    with connect() as conn:
        done = conn.execute(
            "UPDATE loans SET returned_at = now() WHERE id = %s AND borrower = %s AND returned_at IS NULL RETURNING id",
            (loan_id, user),
        ).fetchone()
    if done is None:
        raise HTTPException(404, "not_found")
    return {"returned": loan_id}


@app.get("/api/admin/setup")
def setup_status(user: str = Depends(current_user)):
    """運用者が、初期設定が閉じているかどうかを確かめる。"""
    if user != "operator":
        raise HTTPException(403, "forbidden")
    return {"setup": "closed" if setup.current_step() == "done" else "open"}
