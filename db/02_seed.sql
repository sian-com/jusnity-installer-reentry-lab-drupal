-- 導入が済んで、運用中の環境（すべて架空のデータ）
INSERT INTO setup_progress (id, step, updated_at) VALUES (1, 'done', now() - interval '400 days');

INSERT INTO equipment (name) VALUES
    ('架空プロジェクター 1号'),
    ('架空ノートPC 2号'),
    ('架空会議用マイク 3号');

INSERT INTO loans (equipment_id, borrower, due_on) VALUES
    (1, 'member-a', current_date + 7),
    (2, 'member-b', current_date + 3);
