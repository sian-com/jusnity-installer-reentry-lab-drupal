"""デモ用トークンの照合。値は環境変数から受け取る。"""
import hmac
import os

from fastapi import Header, HTTPException

ENV_OF = {
    "member-a": "LAB_MEMBER_A_TOKEN",
    "member-b": "LAB_MEMBER_B_TOKEN",
    "operator": "LAB_OPERATOR_TOKEN",
}


def load_tokens() -> dict[str, str]:
    tokens = {who: os.environ.get(env, "").strip() for who, env in ENV_OF.items()}
    if not all(tokens.values()) or len(set(tokens.values())) != len(tokens):
        raise RuntimeError("demo tokens must be non-empty and different from each other")
    return tokens


TOKENS = load_tokens()


def current_user(authorization: str | None = Header(None)) -> str:
    """Authorization: Bearer <token> の持ち主を返す。分からなければ 401。"""
    found = None
    if authorization and authorization.startswith("Bearer "):
        given = authorization[len("Bearer "):].strip().encode("utf-8")
        for who, token in TOKENS.items():
            if hmac.compare_digest(given, token.encode("utf-8")):
                found = who
    if found is None:
        raise HTTPException(401, "authentication_required")
    return found
