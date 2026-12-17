import { readFileSync } from 'node:fs';
import { parseEnv } from 'node:util';

const { E2E_ENV_FILE } = process.env;
const keys = E2E_ENV_FILE ? parseEnv(readFileSync(E2E_ENV_FILE, 'utf8')) : process.env;
const deepSeekKey = keys.DEEPSEEK_API_KEY?.trim();
export const useDeepSeek = Boolean(deepSeekKey);
export const apiKey = deepSeekKey || keys.OPENAI_API_KEY?.trim();
if (!apiKey) throw new Error('请在环境变量或 E2E_ENV_FILE 中配置 DEEPSEEK_API_KEY 或 OPENAI_API_KEY');
