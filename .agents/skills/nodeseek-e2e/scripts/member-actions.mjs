import assert from 'node:assert/strict';
import { existsSync, readFileSync, renameSync, unlinkSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { randomUUID } from 'node:crypto';
import { actionPostURL, assertSandboxHeader } from './action-post.mjs';
import { assertSidebarAccount, request, simctl, waitFor } from './simulator.mjs';

// 专用沙盒帖和两个测试账号。执行操作前核对页面身份和楼层，防止写到其他帖子。
const owner = { uid: 78814, name: '回风' };
const peer = { uid: 31037, name: '缭雾' };
const commentID = '14687658';

export async function openActionPost({ start, sidebar, ui, log }) {
  const { id } = actionPostURL();
  await start();
  await sidebar();
  const offset = log().length;
  simctl('openurl', process.env.SIMULATOR_ID, 'nsconnect://post/' + id + '-1');
  await waitFor(() => log().slice(offset).includes('帖子详情加载成功，postID=' + id + ','), '未加载配置的操作测试帖');
  await ui.get('post-' + id);
  if (process.env.E2E_MEMBER_USERNAME === owner.name) await assertSandboxHeader(ui.session, id);
}

async function ownerPost(ctx) {
  assert.equal(process.env.E2E_MEMBER_USERNAME, owner.name);
  assert.equal(actionPostURL().id, '1102663');
  await openActionPost(ctx);
  await ctx.ui.get('post-1102663');
  await ctx.ui.get('编辑帖子');
}

export async function followSync(ctx) {
  const { ui, ids, click, attr } = ctx;
  await ownerPost(ctx);
  async function profile(member) {
    await ctx.start();
    simctl('openurl', process.env.SIMULATOR_ID, 'nsconnect://user/' + member.uid);
    await waitFor(async () => (await ids('name == "user-profile-name" AND label == "' + member.name + '" AND visible == 1')).length,
      '资料页身份不符');
  }
  async function peerState() {
    await profile(peer);
    const button = await ui.get('user-profile-follow-button');
    const label = await attr(button, 'label');
    assert.match(label, /^(关注|已关注.*)$/);
    return label.startsWith('已关注');
  }
  async function change(follow) {
    await ui.tap('user-profile-follow-button');
    if (!follow) await ui.tap('取消关注');
    const message = follow ? '已关注' : '已取消关注';
    await waitFor(async () => (await ids('type == "XCUIElementTypeStaticText" AND label == "' + message + '" AND visible == 1')).length,
      '关注操作未显示预期反馈 ' + message);
  }
  async function verifyList(followed) {
    await profile(owner);
    const stats = await waitFor(async () => (await ids('label MATCHES "关注 [0-9]+" AND visible == 1'))[0], '缺少关注列表入口');
    await click(stats);
    await waitFor(async () => (await ids('label MATCHES "关注 · [0-9]+ 人" AND visible == 1')).length || await ui.find('还没有关注任何人'), '关注列表未加载');
    assert.equal(Boolean(await ui.find(peer.name)), followed);
  }
  const initial = await peerState();
  try {
    await change(!initial);
    assert.equal(await peerState(), !initial);
    await verifyList(!initial);
  } finally {
    if ((await peerState()) !== initial) await change(initial);
    assert.equal(await peerState(), initial);
    await verifyList(initial);
  }
}

export async function pinSync(ctx) {
  const { ui, ids, attr, wda } = ctx;
  const original = '1-reply-' + commentID + '-0';
  const copy = '1-pin-' + commentID + '-0';
  async function state() {
    await ownerPost(ctx);
    await waitFor(async () => await ui.find(copy) || await ui.find(original), '固定测试评论未加载');
    return Boolean(await ui.find(copy));
  }
  async function change(pin) {
    const cell = await ui.get(pin ? original : copy);
    const rect = await wda('/element/' + cell + '/rect');
    await wda('/wda/touchAndHold', { x: rect.x + 5, y: rect.y + Math.min(60, rect.height / 2), duration: 1.2 });
    const action = pin ? '置顶回复' : '取消置顶';
    await ui.tap(action);
    const confirm = await waitFor(async () => (await ids('type == "XCUIElementTypeAlert" AND visible == 1'))[0], '缺少置顶确认框');
    if (pin) await ui.get('置顶这条回复将消耗 5 个鸡腿。');
    const { value: buttons } = await request(ui.session + '/element/' + confirm + '/elements', {
      using: 'predicate string', value: 'type == "XCUIElementTypeButton" AND label == "' + action + '"',
    });
    assert.equal(buttons.length, 1);
    await ctx.click(buttons[0]['element-6066-11e4-a52e-4f735466cecf']);
    const expected = pin ? '已置顶回复' : '已取消置顶';
    await waitFor(async () => {
      const label = await ui.find('post-detail-toast-label');
      return label && await attr(label, 'label') === expected;
    }, '置顶操作未显示 ' + expected);
  }
  if (await state()) return ctx.t.skip('目标评论原本已置顶，保留现状并避免重复扣费');
  try {
    await change(true);
    assert.equal(await state(), true, '重读首页后缺少指定评论的置顶副本');
  } finally {
    if (await state()) await change(false);
    assert.equal(await state(), false, '取消后重读首页仍有置顶副本');
  }
}

export async function sandboxPublishEdit(ctx) {
  const { ui, ids, click, attr, start, sidebar } = ctx;
  await ownerPost(ctx);
  const dir = join(process.env.MIDSCENE_RUN_DIR, '..');
  const stateFile = join(dir, 'sandbox-topic-' + owner.uid + '.json');
  const previous = existsSync(stateFile) && JSON.parse(readFileSync(stateFile, 'utf8'));
  const state = previous && previous.phase !== 'complete' ? previous : { marker: randomUUID().slice(0, 8), phase: 'new' };
  const title = 'NS Connect 沙盒回归 ' + state.marker;
  const original = '沙盒发帖功能测试 ' + state.marker;
  const edited = original + '（已验证编辑）';
  function save(phase) {
    state.phase = phase;
    writeFileSync(stateFile + '.tmp', JSON.stringify(state));
    renameSync(stateFile + '.tmp', stateFile);
  }
  async function mine() {
    await start(); await sidebar(); await ui.tap('post-list-side-menu-extension-posts-button');
    await ui.tap(title);
    const header = await waitFor(async () => (await ids('type == "XCUIElementTypeCell" AND name MATCHES "post-[0-9]+" AND visible == 1'))[0], '我的帖子没有打开本轮主帖');
    const postID = (await attr(header, 'name')).slice(5);
    if (state.postID) assert.equal(postID, state.postID);
    state.postID = postID;
    await assertSandboxHeader(ui.session, postID);
    await ui.get('编辑帖子');
  }
  if (state.phase === 'new') {
    await start(); await sidebar(); await ui.tap('post-list-side-menu-new-discussion-button');
    for (const field of ['title', 'body']) assert.ok(!(await ui.value('new-discussion-' + field)), '编辑器已有草稿，保留原文');
    for (const [field, text] of [['title', title], ['body', original]]) {
      const name = 'new-discussion-' + field;
      await ui.tap(name); await ui.element(name, '/value', { text });
    }
    await ui.tap('new-discussion-settings-button');
    const sandbox = await waitFor(async () => (await ids('type == "XCUIElementTypeButton" AND label == "沙盒" AND visible == 1'))[0], '找不到沙盒版块');
    await click(sandbox); await ui.tap('完成');
    const selected = await ui.element('new-discussion-settings-button', '/attribute/label');
    assert.ok(selected.includes('沙盒'), '未选中沙盒，停止发布');
    assert.equal(await ui.value('new-discussion-title'), title);
    assert.equal(await ui.value('new-discussion-body'), original);
    save('publish-attempted');
    await ui.tap('new-discussion-publish-button');
    await waitFor(async () => !await ui.find('new-discussion-body'), '发布结果未确认，保留标记，禁止重发');
  }
  await mine();
  if (state.phase === 'publish-attempted') {
    await ui.tap('编辑帖子');
    assert.equal(await ui.value('new-discussion-title'), title);
    assert.equal(await ui.value('new-discussion-body'), original);
    await ui.tap('new-discussion-body');
    await ui.element('new-discussion-body', '/clear', {});
    await ui.element('new-discussion-body', '/value', { text: edited });
    assert.equal(await ui.value('new-discussion-body'), edited);
    save('edit-attempted');
    const offset = ctx.log().length;
    await ui.tap('new-discussion-publish-button');
    await waitFor(async () => {
      const response = ctx.log().slice(offset).match(/编辑帖子提交结束: ok=(true|false), status=(\d+)/);
      if (response) assert.equal(response[1], 'true', '站点拒绝编辑，HTTP ' + response[2]);
      const toast = await ui.find('post-detail-toast-label');
      return toast && await attr(toast, 'label') === '已保存修改';
    }, '编辑结果未确认，将重读同一主题');
    await mine();
  }
  await ui.tap('编辑帖子');
  assert.equal(await ui.value('new-discussion-title'), title);
  assert.equal(await ui.value('new-discussion-body'), edited);
  await ui.tap('关闭');
  save('complete');
  ctx.t.diagnostic('已回读同一沙盒主题 ' + state.postID + '；保留样本供后续回归');
}

export async function notificationRead(ctx, all) {
  const { start, sidebar, ui, ids, attr, log, t } = ctx;
  assert.equal(process.env.E2E_MEMBER_USERNAME, owner.name);
  async function inbox() {
    await start(); await sidebar();
    const offset = log().length;
    await ui.tap('post-list-side-menu-notification-button');
    return await waitFor(() => {
      const matches = [...log().slice(offset).matchAll(/应用未读数 [^\n]*server=\{message=(\d+), atMe=(\d+), reply=(\d+), all=(\d+)\}/g)];
      return matches.at(-1);
    }, '通知页未取得本轮服务端未读数');
  }
  const before = await inbox();
  if (!Number(before[4])) return t.skip('回风当前没有未读通知，无法验证未读变已读');
  if (all) {
    await ui.tap('将所有通知标为已读');
    await ui.get('已全部标为已读');
    assert.equal(Number((await inbox())[4]), 0);
    return;
  }
  const tab = Number(before[3]) ? '回复主题' : Number(before[2]) ? '@我' : null;
  if (!tab) return t.skip('只有私信未读，缺少可独立标记的回复或提及通知');
  await ui.tap(tab);
  const record = await waitFor(async () => {
    for (const row of await ids('name BEGINSWITH "notification-record-" AND visible == 1')) {
      const found = await request(ui.session + '/element/' + row + '/elements', {
        using: 'predicate string', value: 'name == "notification-mark-read-button" AND visible == 1',
      });
      if (found.value.length) return { name: await attr(row, 'name'), button: found.value[0]['element-6066-11e4-a52e-4f735466cecf'] };
    }
  }, '没有找到可点的单条未读通知');
  await ctx.click(record.button);
  await ui.get('已标为已读');
  await inbox(); await ui.tap(tab);
  const row = await ui.get(record.name);
  const controls = await request(ui.session + '/element/' + row + '/elements', {
    using: 'predicate string', value: 'name == "notification-mark-read-button" AND visible == 1',
  });
  assert.equal(controls.value.length, 0);
}

export async function switchAccounts(ctx) {
  const { ui, t } = ctx;
  assert.equal(process.env.E2E_MEMBER_USERNAME, owner.name);
  async function chooser(member) {
    await ctx.start();
    await ui.tap('post-list-menu-button');
    await assertSidebarAccount(ui.session, member.name);
    await ui.tap('post-list-side-menu-switch-account-button');
    await ui.get('account-switcher-table-view');
    const row = await ui.get('account-row-' + member.uid);
    assert.ok((await ctx.attr(row, 'label')).includes('当前使用'), '当前账号 UID 不符');
  }
  await chooser(owner);
  const peerRow = 'account-row-' + peer.uid;
  if (!await ui.find(peerRow) || (await ui.element(peerRow, '/attribute/label')).includes('登录已失效')) {
    return t.skip('回风的设备上缺少缭雾的有效已保存会话');
  }
  async function switchTo(member) {
    await ui.tap('account-row-' + member.uid);
    await ui.get('post-list-menu-button');
    await ui.tap('post-list-menu-button');
    await assertSidebarAccount(ui.session, member.name);
  }
  try {
    await switchTo(peer);
    await chooser(peer);
  } finally {
    // 若冷启动或验证中断，先确认当前账号，再恢复回风。
    await ctx.start();
    await ui.tap('post-list-menu-button');
    // 昵称与头像合并为一个可访问元素，子标签的 visible 可能为 false。
    await ui.get('post-list-side-menu-switch-account-button');
    if ((await ctx.ids('name == "post-list-side-menu-name-label" AND label == "' + peer.name + '"')).length) {
      await ui.tap('post-list-side-menu-switch-account-button');
      await switchTo(owner);
    }
    await chooser(owner);
  }
}

export async function blockSync(ctx) {
  const { ui, start, ids } = ctx;
  await ownerPost(ctx);
  async function read() {
    await start(); simctl('openurl', process.env.SIMULATOR_ID, 'nsconnect://user/' + peer.uid);
    await waitFor(async () => (await ids('name == "user-profile-name" AND label == "缭雾" AND visible == 1')).length, '拉黑目标用户不匹配');
    return await waitFor(async () => {
      const button = await ui.find('user-profile-block-button');
      if (!button) return;
      const label = await ctx.attr(button, 'label');
      if (['拉黑', '已拉黑'].includes(label) && String(await ctx.attr(button, 'enabled')) === 'true') return label;
    }, '无法确认黑名单初始状态');
  }
  async function change(block) {
    await ui.tap('user-profile-block-button');
    const action = block ? '拉黑用户' : '解除拉黑';
    const button = await waitFor(async () => (await ids('type == "XCUIElementTypeButton" AND label == "' + action + '" AND visible == 1'))[0], '没有看到黑名单确认操作');
    await ctx.click(button);
    await ui.get((block ? '拉黑' : '解除拉黑') + '成功（缭雾），手动刷新帖子后生效。');
  }
  const before = await read();
  try {
    await change(before === '拉黑');
    assert.notEqual(await read(), before);
  } finally {
    if (await read() !== before) await change(before === '已拉黑');
    assert.equal(await read(), before);
  }
}

async function openSandboxReactionButton(ctx, label) {
  const { ui } = ctx;
  await ownerPost(ctx);
  const cell = await ui.get('1-reply-' + commentID + '-0');
  const authors = await request(ui.session + '/element/' + cell + '/elements', {
    using: 'predicate string', value: 'name == "comment-author-name" AND label CONTAINS "缭雾" AND visible == 1',
  });
  assert.equal(authors.value.length, 1, '指定沙盒评论作者不是缭雾');
  const rows = (await request(ui.session + '/element/' + cell + '/elements', {
    using: 'predicate string', value: 'type == "XCUIElementTypeButton" AND label == "' + label + '" AND visible == 1',
  })).value;
  assert.equal(rows.length, 1);
  return rows[0]['element-6066-11e4-a52e-4f735466cecf'];
}

async function reactionSelected(ctx, item) {
  return (await ctx.wda('/element/' + item + '/selected')) === true;
}

export async function commentLikeReopen(ctx) {
  // 回风已给这条固定评论点过赞。每次打开都冷启动并读取同一楼层。
  for (const visit of ['首次打开', '冷启动重开']) {
    const item = await openSandboxReactionButton(ctx, '点赞');
    const count = await ctx.attr(item, 'value');
    const selected = await reactionSelected(ctx, item);
    ctx.t.diagnostic(visit + '评论 ' + commentID + '，点赞数=' + count + '，选中=' + selected);
    assert.match(String(count), /^[1-9]\d*$/, visit + '应读到至少一个赞');
    if (visit === '冷启动重开') assert.ok(selected, '冷启动重开后，回风已点赞的评论应保持选中');
  }
}

export async function sandboxReaction(ctx, kind) {
  const { ui, attr, t } = ctx;
  const [label, confirm, ack] = {
    like: ['点赞', '确认点赞', '已点赞'],
    chicken: ['投放鸡腿', '投放 1 个', '已投放鸡腿'],
  }[kind];
  const checkpoint = join(process.env.MIDSCENE_RUN_DIR, '..', 'reaction-' + owner.uid + '-' + commentID + '-' + kind + '.json');
  const item = await openSandboxReactionButton(ctx, label);
  if (existsSync(checkpoint)) {
    assert.ok(await reactionSelected(ctx, item), '上次已提交，同一评论重读后仍未选中；保留记录并停止重复提交');
    return t.skip('已回读既有互动记录，保留状态');
  }
  if (await reactionSelected(ctx, item)) return t.skip('指定样本已操作，保留原记录');
  await ctx.click(item);
  await ui.get(confirm);
  writeFileSync(checkpoint, JSON.stringify({ kind, commentID, run: process.env.MIDSCENE_RUN_DIR }), { flag: 'wx' });
  await ui.tap(confirm);
  await waitFor(async () => {
    const toast = await ui.find('post-detail-toast-label');
    if (!toast) return false;
    const message = await attr(toast, 'label');
    if (message && message !== ack && !message.startsWith('正在')) throw Error(label + '被拒绝：' + message);
    return message === ack;
  }, '缺少' + label + '成功提示');
  assert.ok(await reactionSelected(ctx, await openSandboxReactionButton(ctx, label)), '重开后互动状态未保存');
}

export async function withSandboxFavorites(ctx, run) {
  await ownerPost(ctx);
  const dir = join(process.env.MIDSCENE_RUN_DIR, '..');
  const topic = join(dir, 'sandbox-topic-' + owner.uid + '.json');
  const journal = join(dir, 'folder-favorites-' + owner.uid + '.json');
  const temporary = existsSync(journal) ? JSON.parse(readFileSync(journal, 'utf8')) : [];
  const button = 'post-detail-favorite';
  async function open(id) {
    assert.match(id, /^[1-9]\d*$/);
    await ctx.start();
    await ctx.sidebar();
    simctl('openurl', process.env.SIMULATOR_ID, 'nsconnect://post/' + id + '-1');
    await assertSandboxHeader(ctx.ui.session, id);
    await ctx.ui.get('编辑帖子');
    return await ctx.ui.element(button, '/selected') === true;
  }
  async function toggle(desired) {
    await ctx.ui.tap(button);
    const message = desired ? '已收藏' : '已取消收藏';
    await waitFor(async () => {
      const toast = await ctx.ui.find('post-detail-toast-label');
      return toast && await ctx.attr(toast, 'label') === message;
    }, '收藏样本没有显示' + message);
  }
  function save() {
    writeFileSync(journal + '.tmp', JSON.stringify(temporary));
    renameSync(journal + '.tmp', journal);
  }
  try {
    if (!existsSync(topic)) return ctx.t.skip('缺少第二篇回风沙盒主题，请先运行 sandbox-publish-edit');
    const second = JSON.parse(readFileSync(topic, 'utf8')).postID;
    if (!second) return ctx.t.skip('沙盒发帖用例尚未确认第二篇主题的帖号');
    assert.notEqual(second, actionPostURL().id);
    for (const id of [actionPostURL().id, second]) {
      if (await open(id)) continue;
      if (!temporary.includes(id)) { temporary.push(id); save(); }
      await toggle(true);
    }
    await run(ctx);
  } finally {
    while (temporary.length) {
      const id = temporary.at(-1);
      if (await open(id)) await toggle(false);
      assert.equal(await open(id), false, '测试后仍保留临时收藏');
      temporary.pop();
      save();
    }
    if (existsSync(journal)) unlinkSync(journal);
  }
}

// 在沙盒帖第 5 页（离底部超过一屏，或末页已多出一页）发一条评论，点「前往末页」提示，核对落到最新评论所在的底部。
export async function sandboxReplyJump(ctx) {
  const { ui, ids, click, log, agent } = ctx;
  const page = 5;
  const checkpoint = join(process.env.MIDSCENE_RUN_DIR, '..', 'reply-jump-' + owner.uid + '.json');
  if (existsSync(checkpoint)) {
    throw new Error('上次发送结果未确认，先在沙盒帖核对后删除 ' + checkpoint + ' 再重跑，避免重复回帖');
  }
  await ownerPost(ctx);
  let offset = log().length;
  simctl('openurl', process.env.SIMULATOR_ID, 'nsconnect://post/1102663-' + page);
  await waitFor(() => log().slice(offset).includes('帖子详情加载成功，postID=1102663,'), '未加载沙盒帖第 ' + page + ' 页');
  const reply = await waitFor(async () => (await ids('(name == "post-detail-floating-reply-button" OR name == "post-detail-reply-button") AND visible == 1'))[0], '缺少回复入口');
  await click(reply);
  const marker = 'NS Connect 前往末页测试 ' + randomUUID().slice(0, 8);
  await ui.tap('post-detail-reply-text-view');
  await ui.element('post-detail-reply-text-view', '/value', { text: marker });
  assert.equal(await ui.value('post-detail-reply-text-view'), marker);
  writeFileSync(checkpoint, JSON.stringify({ marker, run: process.env.MIDSCENE_RUN_DIR }), { flag: 'wx' });
  offset = log().length;
  await ui.tap('post-detail-reply-send-button');
  await waitFor(() => {
    const events = log().slice(offset);
    assert.ok(!events.includes('Presenter 收到回复提交失败'), '站点拒绝回帖，请查看设备提示');
    return events.includes('Presenter 收到回复提交成功');
  }, '未能确认发送结果');
  // 提示只停留 7 秒；带 visible 的谓词查询要遍历整页，详情页会超时，这里按标识直接定位。
  offset = log().length;
  const shownAt = Date.now();
  const toast = await waitFor(async () => {
    const { value } = await request(ui.session + '/elements', { using: 'accessibility id', value: 'post-detail-toast-action' });
    return value[0]?.['element-6066-11e4-a52e-4f735466cecf'];
  }, '没有出现可点击的前往末页提示');
  console.log('找到前往末页提示，耗时 ' + (Date.now() - shownAt) + 'ms');
  await click(toast);
  await waitFor(() => log().slice(offset).includes('提示中点击前往末页'), '点击提示后没有前往末页');
  await waitFor(async () => !(await ui.find('post-detail-toast-action')), '点击后提示未收起');
  await agent.aiAssert('列表已停在最底部，可见「已经到底了」，其上方是用户「' + owner.name + '」刚发表的评论，正文为「' + marker + '」');
  simctl('io', process.env.SIMULATOR_ID, 'screenshot', join(process.env.MIDSCENE_RUN_DIR, 'reply-jump-bottom.png'));
  unlinkSync(checkpoint);
}
