import assert from 'node:assert/strict';
import { existsSync, readFileSync, renameSync, unlinkSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { randomUUID } from 'node:crypto';
import { setTimeout as delay } from 'node:timers/promises';
import { parseEnv } from 'node:util';
import { waitFor } from './simulator.mjs';

const directory = join(process.env.MIDSCENE_RUN_DIR || '.', '..');
const receipt = join(directory, 'mail-self-receipt-78814.json');

// 服务端还有账号级短时限流，429 可能没有 Retry-After。只重试只读请求。
async function readMailAPI(url, key) {
  for (let attempt = 0; ; attempt++) {
    const result = await fetch(url, {
      headers: { Authorization: 'Bearer ' + key }, redirect: 'error', signal: AbortSignal.timeout(15000),
    });
    if (result.status === 429 && attempt < 2) {
      const seconds = Number(result.headers.get('Retry-After')) || 22;
      assert.ok(seconds <= 90, '邮箱暂时限流，请待服务端窗口恢复后续验');
      await delay(Math.max(1, seconds) * 1000);
      continue;
    }
    assert.ok(result.ok, '读取测试邮箱失败，HTTP ' + result.status);
    return (await result.json()).data;
  }
}

async function testMailbox(ctx) {
  const { ui } = ctx;
  assert.equal(process.env.E2E_MEMBER_USERNAME, '回风');
  const account = parseEnv(readFileSync(process.env.E2E_MEMBER_ENV_FILE, 'utf8'));
  assert.equal(account.E2E_MEMBER_USERNAME, '回风');
  const key = account.E2E_SEEKMAIL_API_KEY?.trim();
  assert.ok(key, '回风的 memberEnvFile 缺少 E2E_SEEKMAIL_API_KEY');
  const mailboxes = await readMailAPI('https://seek.li/openapi/v1/mailboxes', key);
  assert.ok(Array.isArray(mailboxes) && mailboxes.length, '测试 Key 没有可用邮箱');
  await ctx.start();
  await ctx.sidebar();
  await ui.tap('post-list-side-menu-mail-button');
  const bindField = 'seek-mail-bind-key-field';
  await waitFor(async () => await ui.find(bindField) || await ui.find('seek-mail-compose'), '邮箱入口未就绪');
  if (await ui.find(bindField)) {
    await ui.tap(bindField);
    await ui.element(bindField, '/value', { text: key });
    await ui.tap('seek-mail-bind-save');
    await waitFor(async () => {
      assert.ok(!await ui.find('seek-mail-bind-error'), 'SeekMail 绑定失败，请检查 Key 验证和模拟器钥匙串');
      return ui.find('seek-mail-compose');
    }, '绑定后邮箱未就绪');
  }
  return { key, mailboxes };
}

export async function selfMail(ctx) {
  const { ui } = ctx;
  const { key, mailboxes } = await testMailbox(ctx);
  await ui.tap('seek-mail-compose');
  const sender = await ui.element('seek-mail-compose-sender', '/attribute/label');
  assert.ok(typeof sender === 'string' && /^[^\s@,;<>]+@[^\s@,;<>]+\.[^\s@,;<>]+$/.test(sender), '无可用的单个发件地址');
  const mailbox = mailboxes.find(box => box.address === sender);
  assert.ok(mailbox, '界面的发件地址不属于测试 Key 的邮箱');
  const pending = join(directory, 'mail-self-78814.json');
  const prior = existsSync(pending) && JSON.parse(readFileSync(pending, 'utf8'));
  const marker = prior?.marker || 'NS-E2E-' + randomUUID().slice(0, 8);
  if (prior) assert.equal(prior.mailboxID, mailbox.id);
  if (!prior) {
    for (const [field, text] of [['to', sender], ['subject', marker], ['body', '测试邮箱自发自收 ' + marker]]) {
      const name = 'seek-mail-compose-' + field;
      await ui.tap(name);
      await ui.element(name, '/value', { text });
      assert.ok((await ui.value(name)) === text, '邮件字段填写不符：' + field);
    }
    assert.ok(await ui.value('seek-mail-compose-to') === sender, '收件人必须等于当前发件邮箱');
    assert.ok(await ui.element('seek-mail-compose-sender', '/attribute/label') === sender, '发件人发生变化');
    writeFileSync(pending, JSON.stringify({ marker, mailboxID: mailbox.id }), { flag: 'wx' });
    await ui.tap('seek-mail-compose-send');
    await waitFor(async () => {
      const toast = await ui.find('seek-mail-toast-message');
      return toast && await ctx.attr(toast, 'label') === '已提交发送';
    }, '发送后未显示已提交发送');
  }
  const url = new URL('https://seek.li/openapi/v1/mails');
  url.search = new URLSearchParams({ mailbox_id: String(mailbox.id), folder: 'inbox', search: marker });
  const received = await waitFor(async () => {
    const data = await readMailAPI(url, key);
    const matches = (data || []).filter(mail => mail.subject === marker);
    if (!matches.length) return false;
    assert.equal(matches.length, 1, '收件箱存在重复的测试邮件');
    const mail = matches[0];
    assert.ok(mail.fromAddress === sender && mail.toAddress === sender, '实际收发地址必须等于同一测试邮箱');
    assert.ok(mail.bodyText?.includes(marker), '送达的邮件缺少本轮正文');
    return mail;
  }, '收件箱未找到本轮自发邮件，保留标记供续验');
  writeFileSync(receipt + '.tmp', JSON.stringify({ marker, mailboxID: mailbox.id, mailID: received.id, initialRead: received.isRead, initialFlagged: received.isFlagged }));
  renameSync(receipt + '.tmp', receipt);
  unlinkSync(pending);
  if (prior) ctx.t.diagnostic('已续验上次提交的邮件，没有重复发送；本次只核对送达');
}

export async function mailFlags(ctx) {
  if (!existsSync(receipt)) return ctx.t.skip('尚无 mail-self-send 已回读的自发邮件');
  const { ui } = ctx;
  const { key, mailboxes } = await testMailbox(ctx);
  const sample = JSON.parse(readFileSync(receipt, 'utf8'));
  const { marker, mailboxID, mailID } = sample;
  assert.match(marker, /^NS-E2E-[a-f0-9]{8}$/);
  assert.ok(Number.isSafeInteger(mailID) && mailID > 0);
  const address = mailboxes.find(box => box.id === mailboxID)?.address;
  assert.ok(address);
  async function state() {
    const { mail } = await readMailAPI('https://seek.li/openapi/v1/mails/' + mailID, key);
    assert.ok(mail.subject === marker && mail.fromAddress === address && mail.toAddress === address, '邮件与本轮固定样本不符');
    assert.equal(typeof mail.isRead, 'boolean');
    assert.equal(typeof mail.isFlagged, 'boolean');
    return mail;
  }
  const before = await state();
  const restoreRead = sample.initialRead ?? before.isRead;
  const restoreFlagged = sample.initialFlagged ?? before.isFlagged;
  await ui.tap('seek-mail-search-button');
  await ui.tap('seek-mail-search');
  await ui.element('seek-mail-search', '/value', { text: marker + '\n' });
  await ui.tap('seek-mail-row-' + mailID);
  const subject = await ui.get('seek-mail-detail-subject');
  assert.equal(await ctx.attr(subject, 'label'), marker);
  try {
    await delay(2500);
    await waitFor(async () => (await state()).isRead, '打开邮件后仍是未读');
    await ui.tap('seek-mail-detail-star');
    await delay(2500);
    await waitFor(async () => (await state()).isFlagged !== before.isFlagged, '星标没有写入服务端');
  } finally {
    if ((await state()).isFlagged !== restoreFlagged) await ui.tap('seek-mail-detail-star');
    await waitFor(async () => (await state()).isFlagged === restoreFlagged, '未能恢复星标');
    // 在本轮邮件上验证标为未读，然后恢复原始已读状态。
    await ui.tap('seek-mail-detail-unread');
    await waitFor(async () => !(await state()).isRead, '标为未读没有写入服务端');
    if (restoreRead) {
      await ui.tap('seek-mail-row-' + mailID);
      await waitFor(async () => (await state()).isRead, '未能恢复已读状态');
    }
  }
}
