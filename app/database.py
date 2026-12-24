"""PostgreSQL への接続。"""
import os

import psycopg
from psycopg.rows import dict_row

DSN = os.environ["DATABASE_URL"]


def connect():
    return psycopg.connect(DSN, row_factory=dict_row, connect_timeout=3)
