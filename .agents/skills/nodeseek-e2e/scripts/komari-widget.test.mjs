import assert from 'node:assert/strict';
import { execFile, spawn } from 'node:child_process';
import { mkdtemp, open, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { existsSync } from 'node:fs';
import { setTimeout as delay } from 'node:timers/promises';
import { promisify } from 'node:util';

import { caseTest } from './cases.mjs';
import { startKomariFixture } from './komari-fixture.mjs';

const bundle = 'com.mistj.nodeseek';
const group = 'group.' + bundle;
const reportDir = process.env.MIDSCENE_RUN_DIR;
const run = promisify(execFile);
const width = 390, height = 844; // 本用例创建的 iPhone 17e，单位为点。
const labels = {
  open: ['打开', '打開', 'Open'],
  onward: ['继续', '繼續', 'Continue'],
  clear: ['清除文本', '清除文字', 'Clear text', 'Clear Text'],
  editHome: ['编辑', '編輯', 'Edit'],
  done: ['完成', 'Done'],
  addWidget: ['添加小组件', '加入小工具', '新增小工具', 'Add Widget'],
  search: ['搜索小组件', '搜尋小工具', 'Search Widgets'],
  single: ['单台服务器', '單台伺服器', 'Single server'],
  overview: ['服务器总览', '伺服器總覽', 'Server overview'],
  resources: ['资源总览', '資源總覽', 'Resource overview'],
  widgetEdit: ['编辑小组件', '編輯小工具', 'Edit Widget'],
  keyRequired: ['私有面板需要 API Key。请编辑探针并填写 Key。', '私有面板需要 API Key。請編輯探針並填寫 Key。',
    'This private dashboard requires an API key. Edit the probe to enter one.'],
};

async function waitFor(check, message, timeout = 45_000) {
  const deadline = Date.now() + timeout;
  do {
    const result = await check();
    if (result) return result;
    await delay(450);
  } while (Date.now() < deadline);
  throw new Error(message);
}

async function command(file, args, options = {}) {
  const { stdout } = await run(file, args, { timeout: 30_000, maxBuffer: 16 * 1024 * 1024, ...options });
  return stdout.trim();
}

function inputText(udid, text) {
  // AXe 会回显输入，凭据只走 stdin，且关闭其输出。
  return new Promise((resolveInput, rejectInput) => {
    const child = spawn('axe', ['type', '--stdin', '--udid', udid], { stdio: ['pipe', 'ignore', 'ignore'] });
    const timer = setTimeout(() => child.kill(), 30_000);
    const fail = () => rejectInput(new Error('AXe 无法在测试设备上输入文本'));
    child.stdin.on('error', fail);
    child.once('error', fail);
    child.once('close', code => {
      clearTimeout(timer);
      if (code === 0) resolveInput();
      else fail();
    });
    child.stdin.end(text);
  });
}

function watchCredentialsInLogs(udid, keys) {
  const child = spawn('xcrun', ['simctl', 'spawn', udid, 'log', 'stream', '--style', 'compact', '--level', 'debug',
    '--predicate', 'process == "nodeseek" OR process == "ProbeWidget"'], { stdio: ['ignore', 'pipe', 'ignore'] });
  let attached = false;
  let stopped = false;
  let leaked = false;
  let tail = '';
  const matchWindow = Math.max(64, ...keys.map(key => key.length));
  child.stdout.setEncoding('utf8');
  child.stdout.on('data', chunk => {
    const text = tail + chunk;
    attached ||= text.includes('Filtering the log data using') || text.includes('Timestamp');
    leaked ||= keys.some(key => text.includes(key));
    // 保留跨数据块的匹配窗口，不把原始日志写到报告目录。
    tail = text.slice(-matchWindow);
  });
  child.once('error', () => { stopped = true; });
  child.once('close', () => { stopped = true; });
  return {
    ready: () => waitFor(() => {
      assert.ok(!stopped, '模拟器日志流未能启动');
      return attached;
    }, '模拟器日志流没有就绪'),
    assertClean() {
      assert.ok(attached && !stopped, '模拟器日志流在用例结束前中断');
      assert.ok(!leaked, '模拟器日志中出现测试 Key');
    },
    close() { child.kill(); },
  };
}

function flatten(nodes) {
  return nodes.flatMap(node => [node, ...flatten(node.children ?? [])]);
}

function simulator(udid) {
  const simctl = (...args) => command('xcrun', ['simctl', ...args]);
  const axe = (...args) => command('axe', [...args, '--udid', udid]);
  const readAccessibility = async (...args) => {
    try {
      return JSON.parse(await command('axe', ['describe-ui', ...args, '--udid', udid], { timeout: 10_000 }));
    }
    catch (error) {
      if (error instanceof SyntaxError || typeof error.code === 'number' || error.killed) return null;
      throw error;
    }
  };
  const describe = async () => flatten((await readAccessibility()) ?? []);
  const visible = ({ frame }) => frame?.width > 0 && frame.height > 0 &&
    frame.x >= 0 && frame.y >= 0 && frame.x + frame.width / 2 <= width && frame.y + frame.height / 2 <= height;
  const find = async predicate => (await describe()).find(node => visible(node) && predicate(node));
  const findLabel = (names, type) => find(node => names.includes(node.AXLabel?.trim()) && (!type || node.type === type));
  const waitLabel = (names, type) => waitFor(() => findLabel(names, type), '没有看到 ' + names[0]);
  const findID = id => find(node => node.AXUniqueId === id);
  const waitID = id => waitFor(() => findID(id), '没有看到 ' + id);
  const touch = (x, y, duration = 0.12) => axe('touch', '-x', String(Math.round(x)), '-y', String(Math.round(y)),
    '--down', '--up', '--delay', String(duration));
  const tap = ({ frame }, offset) => touch(frame.x + (offset ?? frame.width / 2), frame.y + frame.height / 2);
  const screenshot = path => simctl('io', udid, 'screenshot', path);

  async function prepareAutomation() {
    if ((await describe()).length) return;
    // 新建模拟器有时要打开 Xcode 的模拟器窗口，AXe 才能建立远程会话。
    const developer = await command('xcode-select', ['-p']);
    const hub = resolve(developer, '../Applications/DeviceHub.app');
    const simulatorApp = join(developer, 'Applications/Simulator.app');
    for (const app of [hub, simulatorApp]) {
      if (existsSync(app)) {
        await command('open', ['-a', app]);
        break;
      }
    }
    await waitFor(async () => (await describe()).length, 'AXe 无法建立临时模拟器的自动化会话', 90_000);
  }

  async function openEditor(target) {
    await simctl('terminate', udid, bundle).catch(() => {});
    await command('xcrun', ['simctl', 'launch', udid, bundle, '-appNavigationLayout.layout', 'reading',
      '-appNavigationLayout.hasConfirmedChoice', 'YES'], {
      env: { ...process.env, SIMCTL_CHILD_NODESEEK_E2E_PROBE_EDITOR: target },
    });
    await waitFor(async () => {
      const welcome = await findLabel(labels.onward, 'Button');
      if (welcome) {
        await tap(welcome);
        return false;
      }
      return findID('post-list-menu-button');
    }, 'App 启动后没有显示首页');
    const openLink = () => simctl('openurl', udid, 'nsconnect://probe');
    await openLink();
    return waitFor(async () => {
      // 首页、引导和系统确认框可能同时在树里，每次只读取一次当前界面。
      const nodes = (await describe()).filter(visible);
      const editor = nodes.find(node => node.AXUniqueId === 'probe-editor-url');
      if (editor) return editor;
      const prompt = nodes.find(node => node.type === 'Button' && labels.open.includes(node.AXLabel?.trim()));
      if (prompt) {
        await tap(prompt);
        return false;
      }
      const welcome = nodes.find(node => node.type === 'Button' && labels.onward.includes(node.AXLabel?.trim()));
      if (welcome) {
        await tap(welcome);
        await waitFor(async () => !(await findLabel(labels.onward, 'Button')), '新功能介绍没有关闭');
        await openLink();
        return false;
      }
      return false;
    }, '探针深链没有打开原生编辑页', 90_000);
  }

  async function typeInto(id, value) {
    await tap(await waitID(id), 20);
    await delay(650); // 新设备第一次打开键盘会出现 QuickPath 介绍。
    const keyboardIntro = await findLabel(labels.onward, 'Button');
    if (keyboardIntro) {
      await tap(keyboardIntro);
      await waitFor(async () => !(await findLabel(labels.onward, 'Button')), '键盘介绍没有关闭');
    }
    await inputText(udid, value);
  }

  async function addPanel(panel) {
    await openEditor('new');
    await typeInto('probe-editor-url', panel.url);
    if (panel.key) {
      await waitLabel(['连接失败，点按重试'], 'StaticText');
      await typeInto('probe-editor-api-key', panel.key);
    }
    await saveEditor();
  }

  async function saveEditor() {
    await waitLabel(['连接成功'], 'StaticText');
    await tap(await waitID('probe-editor-save'));
    await waitFor(async () => !(await findID('probe-editor-save')), '保存后编辑页没有关闭');
  }

  function isServerWidget(node) {
    return node.AXLabel === 'NS Connect' && /小组件|小工具|widget/i.test(node.AXValue ?? '');
  }

  async function addWidget(kind) {
    // 空白列缝可从新设备的任一桌面页进入抖动模式。
    await touch(width / 2, height * 0.65, 1.05);
    await tap(await waitLabel(labels.editHome, 'Button'));
    const menuItem = await waitLabel(labels.addWidget, 'Button');
    await tap(menuItem, 85);
    const galleryApp = await waitFor(async () => {
      const result = await find(node => node.type === 'Button' && node.AXLabel === 'NS Connect' &&
        node.frame.width > width * 0.75);
      if (result) return result;
      const search = await findLabel(labels.search);
      if (search?.AXValue !== 'NS') {
        const clear = await findLabel(labels.clear, 'Button');
        if (clear) await tap(clear);
        if (search) await tap(search);
        else await touch(width / 2, height * 0.179);
        await delay(550);
        await inputText(udid, 'NS');
      }
      return false;
    }, '小组件库没有列出 NS Connect');
    await tap(galleryApp);

    // 同一个组件可能有多个尺寸，按当前预览标题找目标，不假定页码。
    let previous;
    let forward = true;
    await waitFor(async () => {
      const preview = await find(node => node.type === 'Button' && node.AXLabel?.startsWith('NS Connect,') &&
        Math.abs(node.frame.x + node.frame.width / 2 - width / 2) < 8 && node.frame.width > 140);
      if (!preview) return false;
      if (labels[kind].some(title => preview.AXLabel.includes(title))) return true;
      const page = [preview.AXLabel, preview.frame.width, preview.frame.height].join('|');
      if (page === previous) forward = !forward;
      previous = page;
      const y = String(Math.round(preview.frame.y + preview.frame.height / 2));
      await axe('swipe', '--start-x', forward ? '305' : '85', '--start-y', y,
        '--end-x', forward ? '85' : '305', '--end-y', y, '--duration', '0.65');
      return false;
    }, '小组件库里没有找到' + labels[kind][0]);
    await waitLabel(labels[kind], 'StaticText');
    await screenshot(join(reportDir, 'preview-' + kind + '.png'));
    await tap(await waitLabel(labels.addWidget, 'Button'));
    await tap(await waitLabel(labels.done, 'Button'));
    await waitFor(() => find(isServerWidget), '小组件没有添加到桌面');
  }

  async function selectWidgetNode(name, nodeNames) {
    const widget = await waitFor(() => find(isServerWidget), '桌面没有单台服务器小组件');
    await touch(widget.frame.x + widget.frame.width / 2, widget.frame.y + widget.frame.width / 2, 1.05);
    await tap(await waitLabel(labels.widgetEdit, 'Button'));
    // 远程表单不在完整 AX 层级中，但可以按点读到配置按钮。
    const choiceButton = async () => {
      const button = await readAccessibility('--point', '312,402');
      if (button?.type === 'Button' && button.frame?.x > width / 2) return button;
    };
    await tap(await waitFor(choiceButton, '小组件设置卡片没有打开'));
    // 17e 上六行都可见。远程选择器有时不暴露行标签，按夹具顺序点击，在设置卡片核对选择结果。
    const index = nodeNames.indexOf(name);
    assert.ok(index >= 0, '夹具没有服务器 ' + name);
    await delay(1_200);
    await touch(70, 141 + 53 * index);
    await waitFor(async () => {
      const selected = await choiceButton();
      return selected?.AXLabel === name || selected?.AXValue === name;
    }, '选择结果没有写入小组件设置卡片');
    await touch(width / 2, height * 0.76);
    await waitFor(() => find(node => isServerWidget(node) && node.frame.width < width * 0.55),
      '没有回到桌面');
  }

  return { describe, waitLabel, waitID, tap, typeInto, prepareAutomation, openEditor, addPanel, saveEditor,
    addWidget, selectWidgetNode, screenshot, simctl };
}

const snapshotReader = `
import json, plistlib, sys
from pathlib import Path
if not Path(sys.argv[1]).is_file():
    print('{}')
    sys.exit()
with open(sys.argv[1], 'rb') as source:
    prefs = plistlib.load(source)
instances = json.loads(prefs.get('probe.instances.v1', b'[]'))
result = {}
for instance in instances:
    value = prefs.get('probe.snapshot.v1.' + instance['id'])
    if value:
        snapshot = json.loads(value)
        result[instance['baseURL']] = {
            "id": instance['id'],
            "fetchedAt": snapshot["fetchedAt"],
            "statuses": [dict(id=status["nodeID"], online=status["online"], cpu=status["metrics"].get("cpuPercent"))
                         for status in snapshot["statuses"].values()],
        }
print(json.dumps(result))
`;

caseTest('komari-widget-private', { timeout: 900_000 }, async t => {
  assert.ok(reportDir, '缺少 E2E 报告目录');
  const scratch = await mkdtemp(join(tmpdir(), 'nodeseek-komari-e2e-'));
  let fixture, udid, ui, logWatch;
  let phase;
  const step = title => {
    phase = title;
    console.log('Komari E2E · ' + title);
  };
  try {
    step('签名构建');
    const derived = resolve(process.env.E2E_DERIVED_DATA ?? '.build/SignedSimDerivedData');
    const app = join(derived, 'Build/Products/Debug-iphonesimulator/nodeseek.app');
    const buildLog = await open(join(reportDir, 'app.log'), 'w');
    try {
      await new Promise((resolveBuild, rejectBuild) => {
        const child = spawn('xcodebuild', [
          '-quiet', '-project', 'nodeseek.xcodeproj', '-scheme', 'nodeseek', '-configuration', 'Debug',
          '-destination', 'generic/platform=iOS Simulator', '-derivedDataPath', derived,
          '-clonedSourcePackagesDirPath', resolve(process.env.SOURCE_PACKAGES ?? '.build/SourcePackages'), 'build',
        ], { stdio: ['ignore', buildLog.fd, buildLog.fd] });
        child.once('error', rejectBuild);
        child.once('close', code => code === 0 ? resolveBuild() : rejectBuild(new Error('签名构建失败，详见 app.log')));
      });
    } finally {
      await buildLog.close();
    }
    await command('codesign', ['--verify', '--strict', app]);
    await command('codesign', ['--verify', '--strict', join(app, 'PlugIns/ProbeWidget.appex')]);

    step('启动临时设备和 HTTPS 面板');
    fixture = await startKomariFixture(scratch);
    udid = await command('xcrun', ['simctl', 'create', 'NodeSeek Komari E2E ' + Date.now(), 'com.apple.CoreSimulator.SimDeviceType.iPhone-17e']);
    ui = simulator(udid);
    await command('xcrun', ['simctl', 'bootstatus', udid, '-b'], { timeout: 120_000 });
    await ui.simctl('keychain', udid, 'add-root-cert', fixture.ca);
    const secrets = [fixture.originalKey, fixture.replacementKey, fixture.secondKey];
    logWatch = watchCredentialsInLogs(udid, secrets);
    await logWatch.ready();
    await command('xcrun', ['simctl', 'install', udid, app], { timeout: 120_000 });
    await ui.prepareAutomation();

    async function snapshot(panel) {
      const raw = await command('python3', ['-c', snapshotReader, prefs]);
      return JSON.parse(raw)[panel.url];
    }

    function widgetRequest(after, panel, path, auth, http, node) {
      return fixture.requests.slice(after).find(item => item.fromWidget && item.panel === panel.id &&
        item.path === path && item.auth === auth && item.http === http && (node === undefined || item.node === node));
    }

    const nodeNames = [fixture.alpha, fixture.beta, fixture.publicPanel].flatMap(panel => panel.nodes);
    async function liveWidget(panel, name, node, after, { select = true, newerThan } = {}) {
      if (select) {
        console.log('Komari E2E · 选择服务器 ' + name);
        await ui.selectWidgetNode(name, nodeNames);
      }
      const auth = panel.key ? 'valid' : 'missing';
      await waitFor(() => widgetRequest(after, panel, '/api/rpc2', auth, 200), name + ' 未由小组件取得实时状态');
      await waitFor(() => widgetRequest(after, panel, '/api/records/load', auth, 200, node), name + ' 未由小组件取得 CPU 历史');
      return waitFor(async () => {
        const sample = await snapshot(panel);
        return sample?.statuses.some(status => status.id === node && status.online && status.cpu === panel.cpu) &&
          (newerThan === undefined || sample.fetchedAt > newerThan) && sample;
      }, name + ' 的共享快照没有预期的新数据');
    }

    async function staleWidget(name, auth, after, baseline) {
      await ui.selectWidgetNode(name, nodeNames);
      await waitFor(() => widgetRequest(after, fixture.alpha, '/api/nodes', auth, 401), name + ' 未观察到小组件鉴权失败');
      // 等待系统偏好写回，避免在小组件处理完失败结果前读取快照。
      await delay(1_500);
      assert.deepEqual(await snapshot(fixture.alpha), baseline, '鉴权失败后修改了上次成功的共享快照');
    }

    step('在 App 输入两个私有面板的 Key 和一个公开面板');
    await ui.addPanel(fixture.alpha);
    const container = await ui.simctl('get_app_container', udid, bundle, group);
    const prefs = join(container, 'Library/Preferences', group + '.plist');
    await waitFor(() => snapshot(fixture.alpha), '保存后没有生成 Alpha 快照');
    for (const panel of [fixture.beta, fixture.publicPanel]) {
      await ui.addPanel(panel);
      await waitFor(() => snapshot(panel), panel.id + ' 保存后没有生成 App 快照');
    }

    step('终止 App 后按所选实例刷新小组件');
    await ui.simctl('terminate', udid, bundle);
    const appSnapshot = await snapshot(fixture.alpha);
    const afterTermination = fixture.requests.length;
    await ui.addWidget('single');
    await liveWidget(fixture.alpha, 'Alpha One', 'alpha-1', afterTermination, {
      select: false, newerThan: appSnapshot.fetchedAt,
    });
    await liveWidget(fixture.beta, 'Beta Server', 'beta-1', fixture.requests.length);
    await liveWidget(fixture.publicPanel, 'Public Server', 'public-1', fixture.requests.length);
    await ui.screenshot(join(reportDir, 'widget-public.png'));

    step('服务端撤销旧 Key 后保留原快照');
    const baseline = await snapshot(fixture.alpha);
    fixture.rotate();
    await staleWidget('Alpha Two', 'invalid', fixture.requests.length, baseline);
    await ui.screenshot(join(reportDir, 'widget-revoked.png'));

    step('在 App 清除旧 Key');
    async function editAlpha() {
      await ui.openEditor(baseline.id);
      const address = await ui.waitID('probe-editor-url');
      assert.ok(address.AXValue === fixture.alpha.url, '编辑页没有选中隔离测试面板 Alpha');
    }
    await editAlpha();
    await ui.tap(await ui.waitID('probe-editor-api-key'), 20);
    await ui.tap(await ui.waitLabel(labels.clear, 'Button'));
    await ui.waitLabel(labels.keyRequired, 'StaticText');
    await ui.tap(await ui.waitID('probe-editor-save'));
    await waitFor(async () => !(await ui.describe()).some(node => node.AXUniqueId === 'probe-editor-save'), '清除 Key 后没有保存');
    await ui.simctl('terminate', udid, bundle);

    step('清除 Key 后小组件重试并保留原快照');
    await staleWidget('Alpha Three', 'missing', fixture.requests.length, baseline);

    step('换 Key 后小组件取得新状态和历史');
    await editAlpha();
    await ui.typeInto('probe-editor-api-key', fixture.replacementKey);
    await ui.saveEditor();
    await ui.simctl('terminate', udid, bundle);
    const appReplacement = await snapshot(fixture.alpha);
    await liveWidget(fixture.alpha, 'Alpha Four', 'alpha-4', fixture.requests.length, {
      newerThan: appReplacement.fetchedAt,
    });
    await ui.screenshot(join(reportDir, 'widget-replaced.png'));

    step('在桌面并列添加服务器总览和资源总览');
    for (const kind of ['overview', 'resources']) {
      const start = fixture.requests.length;
      await ui.addWidget(kind);
      for (const panel of [fixture.alpha, fixture.beta, fixture.publicPanel]) {
        const auth = panel.key ? 'valid' : 'missing';
        await waitFor(() => widgetRequest(start, panel, '/api/rpc2', auth, 200), labels[kind][0] + ' 未刷新 ' + panel.id);
      }
      await ui.screenshot(join(reportDir, 'widget-' + kind + '.png'));
    }

    step('检查凭据没有出现在共享存储和日志中');
    assert.ok(!fixture.requests.some(request => request.keyInURL), '探针请求的 URL 中出现测试 Key');
    const stored = await readFile(prefs);
    assert.ok(!secrets.some(key => stored.includes(key)), '共享配置或快照中出现测试 Key');
    logWatch.assertClean();
    t.diagnostic('App 终止后两套私有 Key 和公开面板均完成独立刷新，失效快照保留原时间，换 Key 后取得 88% CPU');
  } catch (error) {
    if (ui) {
      try {
        const screen = JSON.stringify(await ui.describe());
        const secrets = [fixture.originalKey, fixture.replacementKey, fixture.secondKey];
        // 输入焦点意外丢失时，先收起 App，避免把凭据截进报告。
        if (secrets.some(key => screen.includes(key))) await ui.simctl('terminate', udid, bundle);
        await ui.screenshot(join(reportDir, 'komari-widget-private-failure.png'));
      } catch {}
    }
    throw new Error(phase + '失败：' + error.message);
  } finally {
    logWatch?.close();
    fixture?.close();
    if (fixture) await writeFile(join(reportDir, 'komari-requests.json'), JSON.stringify(fixture.requests, null, 2));
    if (udid) {
      await command('xcrun', ['simctl', 'shutdown', udid]).catch(() => {});
      await command('xcrun', ['simctl', 'delete', udid]);
    }
    await rm(scratch, { recursive: true, force: true });
  }
});
