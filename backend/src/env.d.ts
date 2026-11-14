// 只声明用到的 Workers 运行时类型，省掉 @cloudflare/workers-types 依赖。
interface D1Result<T = Record<string, unknown>> {
  results: T[];
  success: boolean;
  meta: { changes?: number; last_row_id?: number; rows_read?: number; rows_written?: number };
}
interface D1PreparedStatement {
  bind(...values: unknown[]): D1PreparedStatement;
  first<T = Record<string, unknown>>(): Promise<T | null>;
  all<T = Record<string, unknown>>(): Promise<D1Result<T>>;
  run(): Promise<D1Result>;
}
interface D1Database {
  prepare(query: string): D1PreparedStatement;
  batch<T = Record<string, unknown>>(statements: D1PreparedStatement[]): Promise<D1Result<T>[]>;
}
interface ExecutionContext {
  waitUntil(promise: Promise<unknown>): void;
}

interface Env {
  DB: D1Database;
  LLM_API_KEY?: string;
  LLM_BASE_URL: string;
  LLM_MODELS: string;
  BILLING_ENABLED: string;
  FREE_SCANS_PER_MONTH: string;
  PRO_SCANS_PER_MONTH: string;
  BUNDLE_ID: string;
  PRO_PRODUCT_IDS: string;
  PUBLIC_BASE_URL: string;
  APP_SCHEME: string;
}
