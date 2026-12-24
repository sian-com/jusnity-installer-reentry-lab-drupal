-- 架空の備品貸出システムの表（非公式・架空データの教材）
CREATE ROLE loan_app LOGIN PASSWORD 'loan_app_demo_pass' NOSUPERUSER NOCREATEDB NOCREATEROLE;

-- 導入の進み具合。1行だけを使う。step は site → finish → done の順に進む
CREATE TABLE setup_progress (
    id         INT PRIMARY KEY CHECK (id = 1),
    step       TEXT NOT NULL CHECK (step IN ('site', 'finish', 'done')),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE equipment (
    id   SERIAL PRIMARY KEY,
    name TEXT NOT NULL
);

CREATE TABLE loans (
    id           SERIAL PRIMARY KEY,
    equipment_id INT NOT NULL REFERENCES equipment (id),
    borrower     TEXT NOT NULL,
    due_on       DATE NOT NULL,
    returned_at  TIMESTAMPTZ
);

GRANT SELECT, INSERT, UPDATE ON setup_progress, loans TO loan_app;
-- UPDATE は、貸出のときに備品の行をロックするために使う
GRANT SELECT, UPDATE ON equipment TO loan_app;
GRANT USAGE ON SEQUENCE loans_id_seq TO loan_app;
