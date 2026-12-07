import { request, waitFor } from './simulator.mjs';

// 历史账号沿用固定回帖样本。其他账号的写操作需指向其专用测试帖。
export function actionPostURL() {
  const url = process.env.E2E_ACTION_POST_URL || (process.env.E2E_MEMBER_USERNAME === '缭雾'
    ? 'https://www.nodeseek.com/post-1016685-1' : '');
  const match = /^https:\/\/www\.nodeseek\.com\/post-([1-9]\d*)-1$/.exec(url);
  if (!match) throw new Error('请在当前账号配置 actionTestPostURL，使用固定测试帖第一页的 HTTPS 地址');
  if (process.env.E2E_MEMBER_USERNAME === '回风' && match[1] !== '1102663') {
    throw new Error('回风的公开写入仅在已核实的沙盒样本 1102663 上执行');
  }
  return { url, id: match[1] };
}

export async function assertSandboxHeader(session, postID) {
  await waitFor(async () => {
    const headers = await request(session + '/elements', {
      using: 'predicate string', value: 'name == ' + JSON.stringify('post-' + postID) + ' AND visible == 1',
    });
    const id = headers.value[0]?.['element-6066-11e4-a52e-4f735466cecf'];
    if (!id) return false;
    const category = await request(session + '/element/' + id + '/elements', {
      using: 'predicate string', value: '((name == "detail-floor-metadata" AND (label == "沙盒" OR label ENDSWITH "· 沙盒")) OR (name == "comment-author-name" AND (value == "沙盒" OR value ENDSWITH "· 沙盒"))) AND visible == 1',
    });
    return category.value.length > 0;
  }, '主楼元数据中未读到沙盒版块，停止操作');
}
