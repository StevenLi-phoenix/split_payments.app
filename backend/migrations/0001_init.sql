-- 设备：匿名注册，token 只存哈希
CREATE TABLE devices (
  id TEXT PRIMARY KEY,
  token_hash TEXT NOT NULL,
  name TEXT,
  created_at INTEGER NOT NULL,
  last_seen_at INTEGER,
  ip_hash TEXT,
  pro_product TEXT,
  pro_expires_at INTEGER,
  pro_original_tx TEXT,
  plan_override TEXT            -- 'owner' = 不限量（手工授予）
);
CREATE INDEX devices_ip ON devices (ip_hash, created_at);
CREATE INDEX devices_tx ON devices (pro_original_tx);

-- 小票识别：每次调用一行，raw 是 LLM 原始输出（先落盘再解析）
CREATE TABLE scans (
  id TEXT PRIMARY KEY,
  device_id TEXT NOT NULL,
  created_at INTEGER NOT NULL,
  month TEXT NOT NULL,          -- 'YYYY-MM' (UTC)，配额按月
  status TEXT NOT NULL,         -- pending | ok | not_receipt | error
  model TEXT,
  latency_ms INTEGER,
  image_bytes INTEGER,
  raw TEXT,
  error TEXT
);
CREATE INDEX scans_device_month ON scans (device_id, month, status);

-- 共享账本：seq 是账本内单调递增的变更序号
CREATE TABLE ledgers (
  id TEXT PRIMARY KEY,
  invite_code TEXT NOT NULL UNIQUE,
  seq INTEGER NOT NULL DEFAULT 0,
  created_by TEXT NOT NULL,
  created_at INTEGER NOT NULL
);

CREATE TABLE ledger_devices (
  ledger_id TEXT NOT NULL,
  device_id TEXT NOT NULL,
  joined_at INTEGER NOT NULL,
  PRIMARY KEY (ledger_id, device_id)
);
CREATE INDEX ledger_devices_device ON ledger_devices (device_id);

-- 账本里的记录（ledger 元信息 / member / expense），data 是客户端定义的 JSON
CREATE TABLE records (
  ledger_id TEXT NOT NULL,
  id TEXT NOT NULL,
  kind TEXT NOT NULL,
  data TEXT NOT NULL,
  updated_at INTEGER NOT NULL,  -- 客户端毫秒时间戳，last-write-wins
  deleted INTEGER NOT NULL DEFAULT 0,
  seq INTEGER NOT NULL,
  updated_by TEXT,
  PRIMARY KEY (ledger_id, id)
);
CREATE INDEX records_seq ON records (ledger_id, seq);
