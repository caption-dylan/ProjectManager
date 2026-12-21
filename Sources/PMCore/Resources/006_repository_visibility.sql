-- 保存用户移除的仓库；扫描不得重新显示，重新添加配置时恢复。
BEGIN IMMEDIATE;
ALTER TABLE project_repository ADD COLUMN is_hidden INTEGER NOT NULL DEFAULT 0 CHECK (is_hidden IN (0,1));
PRAGMA user_version=6;
COMMIT;
