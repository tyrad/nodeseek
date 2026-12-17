import { apiKey, useDeepSeek } from './api-key.mjs';

const env = process.env;
env.MIDSCENE_MODEL_API_KEY = apiKey;
env.MIDSCENE_MODEL_BASE_URL = useDeepSeek ? 'https://api.deepseek.com' : 'https://api.openai.com/v1';
env.MIDSCENE_MODEL_NAME = useDeepSeek ? 'deepseek-flash' : 'gpt-6-sol';
env.MIDSCENE_MODEL_FAMILY = useDeepSeek ? 'deepseek' : 'gpt-6';
export const { agentFromWebDriverAgent } = await import('@midscene/ios');
