import assert from 'node:assert/strict';
import { execFile, spawn } from 'node:child_process';
import { mkdtemp, open, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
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
  attention: ['需要关注', '需要關注', 'Needs attention'],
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
      // 小组件库翻页时 AXe 偶发崩溃，交给外层限时轮询重新读取当前页。
      if (error instanceof SyntaxError || typeof error.code === 'number' || error.killed || error.signal === 'SIGSEGV') return null;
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
  // 新设备首页帖子多，整棵 AX 树有时 10 秒内读不完、返回空；先按点读左上角的菜单按钮，再退回整棵树。
  const appInFront = async () => {
    const menu = await readAccessibility('--point', '25,63');
    if (menu?.AXUniqueId === 'post-list-menu-button') return menu;
    return (await findID('post-list-menu-button')) ||
      (await find(node => node.type === 'Application' && node.AXLabel === 'NS Connect'));
  };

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
      return appInFront();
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

    // 同一个组件可能有多个尺寸，按当前页标题和预览大小找目标，不假定页码。
    // 详情页有时不进入完整 AX 树（读到的还是搜索列表），标题、预览和按钮都按点读取。
    const atPoint = async (x, y) => readAccessibility('--point', Math.round(x) + ',' + Math.round(y));
    const isTitle = node => node?.type === 'StaticText' && labels[kind].some(title => node.AXLabel?.trim() === title);
    // 「需要关注」在第 6 页，每翻一页要读两次并等动画，给足时间。
    let previous;
    let forward = true;
    await waitFor(async () => {
      const title = await atPoint(width / 2, height * 0.27);
      if (!title) return false;
      if (isTitle(title)) return true;
      const preview = await atPoint(width / 2, height * 0.57);
      if (!title?.AXLabel && preview?.type !== 'Button') return false;
      const page = [title?.AXLabel, preview?.frame?.width, preview?.frame?.height].map(String).join('|');
      if (page === previous) forward = !forward;
      previous = page;
      const y = String(Math.round(height * 0.57));
      await axe('swipe', '--start-x', forward ? '305' : '85', '--start-y', y,
        '--end-x', forward ? '85' : '305', '--end-y', y, '--duration', '0.65');
      await delay(700);
      return false;
    }, '小组件库里没有找到' + labels[kind][0], 120_000);
    await screenshot(join(reportDir, 'preview-' + kind + '.png'));
    const addButton = await waitFor(async () => {
      const node = await atPoint(width / 2, height * 0.9);
      if (['Button', 'StaticText'].includes(node?.type) && labels.addWidget.some(text => node.AXLabel?.includes(text))) return node;
      return findLabel(labels.addWidget, 'Button');
    }, '没有看到' + labels.addWidget[0]);
    await tap(addButton);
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

  // 不进编辑页，只打开探针列表让 App 刷新一次并通知小组件重载。
  async function openProbeList(until) {
    await simctl('terminate', udid, bundle).catch(() => {});
    await command('xcrun', ['simctl', 'launch', udid, bundle, '-appNavigationLayout.layout', 'reading',
      '-appNavigationLayout.hasConfirmedChoice', 'YES']);
    await waitFor(appInFront, 'App 启动后没有显示首页');
    await simctl('openurl', udid, 'nsconnect://probe');
    await waitFor(async () => {
      if (await until()) return true;
      const prompt = await find(node => node.type === 'Button' &&
        [...labels.open, ...labels.onward].includes(node.AXLabel?.trim()));
      if (prompt) await tap(prompt);
      return false;
    }, '探针列表没有刷新', 90_000);
  }

  return { describe, find, waitLabel, waitID, tap, touch, typeInto, openProbeList, prepareAutomation, openEditor, addPanel, saveEditor,
    addWidget, selectWidgetNode, screenshot, simctl, readAccessibility };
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
    suffix = '.' + instance['configurationID'] if instance.get('configurationID') else ''
    value = prefs.get('probe.snapshot.v1.' + instance['id'] + suffix)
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

async function signedBuild() {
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
  return app;
}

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
    const app = await signedBuild();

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

// 桌面小组件的文字不进无障碍树，按截图 OCR 后按行比对，颜色用文字像素的色相判断。
async function compileWidgetReader(directory) {
  const binary = join(directory, 'widget-ocr');
  await command('xcrun', ['swiftc', '-O', fileURLToPath(new URL('./widget-ocr.swift', import.meta.url)), '-o', binary],
    { timeout: 180_000 });
  return async (png, frame) => {
    const { stdout } = await run('file', [png]);
    const pixels = Number(/(\d+) x \d+/.exec(stdout)[1]);
    const scale = pixels / width;
    // 按钮框包含下方的 App 名称，只取小组件本体。
    const area = [frame.x, frame.y, frame.width, frame.height - 26].map(value => String(Math.round(value * scale)));
    const blocks = JSON.parse(await command(binary, [png, ...area]))
      // OCR 偶尔把行尾句号、图标读成文字（如「6%。」「x离线」），去掉后再比对。
      .map(block => ({ ...block, text: block.text.replace(/\s+/g, '').replace(/[。．.,，]+$/u, '') }))
      .filter(block => block.text)
      .sort((a, b) => a.y + a.h / 2 - (b.y + b.h / 2));
    const rows = [];
    for (const block of blocks) {
      const center = block.y + block.h / 2;
      const last = rows.at(-1);
      if (last && Math.abs(last.center - center) < 8 * scale) last.blocks.push(block);
      else rows.push({ center, blocks: [block] });
    }
    return rows.map(row => {
      row.blocks.sort((a, b) => a.x - b.x);
      return { text: row.blocks.map(block => block.text).join(' '), blocks: row.blocks };
    });
  };
}

// 小组件用系统红和橙；Vision 读到的平均色相分别约 4° 和 31°。
function tint(block) {
  if (block.hue === undefined) return 'plain';
  if (block.hue < 18 || block.hue > 340) return 'red';
  if (block.hue >= 18 && block.hue < 50) return 'orange';
  return 'other';
}

function assertWidgetRows(rows, expected, forbidden, label) {
  const dump = rows.map(row => row.text).join(' / ');
  assert.equal(rows.length, expected.length, label + ' 行数不对：' + dump);
  expected.forEach(([pattern, tints = {}], index) => {
    const row = rows[index];
    assert.match(row.text, pattern, label + ' 第 ' + (index + 1) + ' 行不对：' + dump);
    for (const [text, color] of Object.entries(tints)) {
      // $last 指本行最后一块，用于不同语言文字不同的状态说明。
      const block = text === '$last' ? row.blocks.at(-1) : row.blocks.find(item => item.text === text);
      assert.ok(block, label + ' 第 ' + (index + 1) + ' 行没有读到 ' + text + '：' + row.text);
      // plain 只要求没有警示色：识别框有时带上相邻的蓝紫进度条。
      const actual = color === 'plain' && !['red', 'orange'].includes(tint(block)) ? 'plain' : tint(block);
      assert.equal(actual, color, label + ' 中 ' + text + ' 应为 ' + color + '：' + row.text);
    }
  });
  for (const name of forbidden) assert.ok(!dump.includes(name), label + ' 不应列出 ' + name + '：' + dump);
}

// 中号「需要关注」：逐台 CPU 和内存，超过 4 台时第 4 行汇总其余机器。
caseTest('komari-widget-attention', { timeout: 900_000 }, async t => {
  assert.ok(reportDir, '缺少 E2E 报告目录');
  const scratch = await mkdtemp(join(tmpdir(), 'nodeseek-komari-e2e-'));
  let fixture, udid, ui;
  let phase;
  const step = title => {
    phase = title;
    console.log('Komari E2E · ' + title);
  };
  try {
    step('签名构建');
    const app = await signedBuild();

    step('启动临时设备和 HTTPS 面板');
    fixture = await startKomariFixture(scratch);
    udid = await command('xcrun', ['simctl', 'create', 'NodeSeek Komari E2E ' + Date.now(), 'com.apple.CoreSimulator.SimDeviceType.iPhone-17e']);
    ui = simulator(udid);
    await command('xcrun', ['simctl', 'bootstatus', udid, '-b'], { timeout: 120_000 });
    await ui.simctl('keychain', udid, 'add-root-cert', fixture.ca);
    await command('xcrun', ['simctl', 'install', udid, app], { timeout: 120_000 });
    await ui.prepareAutomation();

    const readWidget = await compileWidgetReader(scratch);
    const fleetFetch = (after, fromWidget) => fixture.requests.slice(after).find(item => item.panel === 'fleet' &&
      item.path === '/api/rpc2' && item.http === 200 && item.fromWidget === fromWidget);
    // 小组件重载后可能先显示上一版，读到期望行数并通过断言才算稳定。
    async function expectWidget(name, expected, forbidden) {
      let failure;
      const ok = await waitFor(async () => {
        const widget = await ui.find(node => node.AXLabel === 'NS Connect' && /小组件|小工具|widget/i.test(node.AXValue ?? '') &&
          node.frame.width > width * 0.8);
        if (!widget) return false;
        const png = join(reportDir, name + '.png');
        await ui.screenshot(png);
        const rows = await readWidget(png, widget.frame);
        try {
          assertWidgetRows(rows, expected, forbidden, name);
          return rows;
        } catch (error) {
          failure = error;
          return false;
        }
      }, name + ' 没有显示预期内容', 60_000).catch(error => { throw failure ?? error; });
      t.diagnostic(name + '：' + ok.map(row => row.text).join(' / '));
    }

    step('在 App 添加 7 台机器的公开面板');
    await ui.addPanel(fixture.fleet);
    await ui.simctl('terminate', udid, bundle);

    step('桌面添加需要关注并由小组件自行刷新');
    const start = fixture.requests.length;
    await ui.addWidget('attention');
    await waitFor(() => fleetFetch(start, true), '需要关注小组件没有请求面板');
    // 7 台里 4 台有问题：离线、CPU 95%、硬盘 96% 列前三，快到期的那台只在第 4 行计数。
    await expectWidget('widget-attention-alerts', [
      [/6[\/1lI|]7在线|6[\/1lI|]7online/i],
      [/FleetDown \S*(离线2小时|Offline2h)$/, { $last: 'red' }],
      [/FleetHot 95% 41%$/, { '95%': 'red', '41%': 'plain' }],
      [/FleetDisk 96%( \S+)? 6% 22%$/, { '96%': 'red', '6%': 'plain', '22%': 'plain' }],
      [/(另有1台需要关注|Alsoflagged:1)$/, { $last: 'orange' }],
    ], ['FleetRenew', 'FleetEdge', 'FleetCache', 'FleetBatch']);

    step('负载恢复后到期机器排第一，其余按 CPU 排序并汇总上限');
    fixture.calmFleet();
    const calmStart = fixture.requests.length;
    await ui.openProbeList(() => fleetFetch(calmStart, false));
    await ui.simctl('terminate', udid, bundle);
    const calm = [
      [/7[\/1lI|]7在线|7[\/1lI|]7online/i],
      [/FleetRenew ?\S*(3天|3d) 12% 31%$/, { '12%': 'plain', '31%': 'plain' }],
      [/FleetHot 83% 41%$/, { '83%': 'orange', '41%': 'plain' }],
      [/FleetEdge 72% 58%$/, { '72%': 'plain', '58%': 'plain' }],
      [/^(其余4台都不超过|Other4atmost) 61% 87%$/],
    ];
    const hidden = ['FleetDown', 'FleetDisk', 'FleetCache', 'FleetBatch'];
    await expectWidget('widget-attention-calm', calm, hidden);

    step('深色模式下同样可读');
    await ui.simctl('ui', udid, 'appearance', 'dark');
    await expectWidget('widget-attention-calm-dark', calm, hidden);
    // 面板有延迟任务也默认关闭，小组件无需再请求清单。
    const taskRequests = fixture.requests.filter(item => item.panel === 'fleet' && item.path === '/api/task/ping');
    assert.ok(taskRequests.some(item => !item.fromWidget && item.http === 200));
    assert.ok(!taskRequests.some(item => item.fromWidget));
  } catch (error) {
    if (ui) {
      await ui.screenshot(join(reportDir, 'komari-widget-attention-failure.png')).catch(() => {});
      // 这条用例不输入凭据，可以保存现场的无障碍树，方便查看 AXe 实际读到的控件。
      await ui.describe().then(nodes => writeFile(join(reportDir, 'komari-widget-attention-failure.json'),
        JSON.stringify(nodes.map(({ type, AXLabel, AXValue, frame }) => ({ type, AXLabel, AXValue, frame })), null, 2)))
        .catch(() => {});
    }
    throw new Error(phase + '失败：' + error.message);
  } finally {
    fixture?.close();
    if (fixture) await writeFile(join(reportDir, 'komari-requests.json'), JSON.stringify(fixture.requests, null, 2));
    if (udid && !process.env.E2E_KEEP_DEVICE) {
      await command('xcrun', ['simctl', 'shutdown', udid]).catch(() => {});
      await command('xcrun', ['simctl', 'delete', udid]);
    }
    await rm(scratch, { recursive: true, force: true });
  }
});

async function selectRoute(ui, widget, readWidget, prefix) {
  await ui.touch(widget.frame.x + widget.frame.width / 2, widget.frame.y + 65, 1.05);
  await ui.tap(await ui.waitLabel(labels.widgetEdit, 'Button'));
  const latencyButton = async () => {
    const node = await ui.readAccessibility('--point', '301,454');
    if (node?.type === 'Button' && node.frame?.x > width / 2) return node;
  };
  await ui.tap(await waitFor(latencyButton, '延迟监测选项没有打开'));
  // 菜单从下往上弹出时就能读到文字，等连续两帧位置稳定再按实际位置选择。
  const png = join(reportDir, prefix + '-options.png');
  let last;
  const option = await waitFor(async () => {
    await ui.screenshot(png);
    const rows = await readWidget(png, { x: 0, y: 0, width, height });
    const line = rows.flatMap(row => row.blocks).find(block => /CU-HK/i.test(block.text));
    const stable = line && last && Math.abs(last.y - line.y) < 5 && Math.abs(last.x - line.x) < 5;
    last = line;
    return stable && line;
  }, '线路菜单没有 CU-HK');
  const scale = Number(/(\d+) x \d+/.exec((await run('file', [png])).stdout)[1]) / width;
  await ui.touch((option.x + option.w / 2) / scale, (option.y + option.h / 2) / scale);
  await waitFor(async () => {
    const selected = await latencyButton();
    return selected?.AXLabel === 'CU-HK' || selected?.AXValue === 'CU-HK';
  }, 'CU-HK 没有写入组件配置');
  await ui.screenshot(join(reportDir, prefix + '-configured.png'));
  await ui.touch(190, 682);
}

caseTest('cfsm-widget-latency', { timeout: 900_000 }, async t => {
  const scratch = await mkdtemp(join(tmpdir(), 'nodeseek-cfsm-e2e-'));
  let fixture, udid, ui;
  try {
    const app = await signedBuild();
    fixture = await startKomariFixture(scratch, { cfOnly: true });
    udid = await command('xcrun', ['simctl', 'create', 'NodeSeek CF E2E ' + Date.now(), 'com.apple.CoreSimulator.SimDeviceType.iPhone-17e']);
    ui = simulator(udid);
    await command('xcrun', ['simctl', 'bootstatus', udid, '-b'], { timeout: 120_000 });
    await ui.simctl('keychain', udid, 'add-root-cert', fixture.ca);
    await command('xcrun', ['simctl', 'install', udid, app], { timeout: 120_000 });
    await ui.prepareAutomation();
    const readWidget = await compileWidgetReader(scratch);
    console.log('CF E2E · 添加公开面板');
    await ui.openEditor('new');
    await ui.tap(await ui.waitID('probe-editor-type'));
    await ui.tap(await ui.waitLabel(['CF-Server-Monitor'], 'Button'));
    await ui.typeInto('probe-editor-url', fixture.cfsm.url);
    await ui.saveEditor();
    const card = await waitFor(() => ui.find(node => node.AXLabel?.includes('HK-01') &&
      node.AXLabel.includes('CT-HK') && node.AXLabel.includes('28 ms')), '卡片未显示 CF 线路');
    await ui.screenshot(join(reportDir, 'cf-card.png'));
    await ui.tap(card);
    await delay(1100);
    const hasTimeout = () => ui.find(node => node.AXLabel?.includes('Tokyo') && /超时|逾時|Timeout/i.test(node.AXLabel));
    if (!await hasTimeout()) {
      await command('axe', ['swipe', '--udid', udid, '--start-x', '185', '--start-y', '704',
        '--end-x', '185', '--end-y', '380', '--duration', '0.7']);
    }
    await waitFor(hasTimeout, '详情页未显示自定义线路超时');
    await ui.screenshot(join(reportDir, 'cf-detail.png'));
    console.log('CF E2E · 选择长条线路');
    await ui.simctl('terminate', udid, bundle);
    await ui.addWidget('attention');
    const widget = await waitFor(() => ui.find(node => node.AXLabel === 'NS Connect' && node.frame.width > width * 0.8),
      '未找到长条组件');
    const screenshot = async name => {
      const png = join(reportDir, name + '.png');
      await ui.screenshot(png);
      return (await readWidget(png, widget.frame)).map(row => row.text).join(' / ');
    };
    await waitFor(async () => (await screenshot('cf-default')).includes('HK-01'), '桌面未展示 CF 节点');
    assert.doesNotMatch(await screenshot('cf-default'), /28\s*ms|165\s*ms|CU-HK|CT-HK/i);
    await selectRoute(ui, widget, readWidget, "cf");
    await waitFor(async () => /165\s*ms/i.test(await screenshot('cf-selected')), '桌面未显示所选 CU-HK 线路');
    const selected = await screenshot('cf-selected');
    t.diagnostic(selected);
    assert.match(selected, /CU-HK/i);
    assert.match(selected, /HK-01[^/]*165\s*ms/i);
    assert.match(selected, /SG-02[^/]*(超时|逾時|Timeout)/i);
    assert.match(selected, /JP-03/);
    assert.doesNotMatch(selected, /JP-03[^/]*(ms|超时|逾時|Timeout)/i);
    assert.ok(!fixture.requests.some(item => item.path === '/api/task/ping'));
  } catch (error) {
    if (ui) await ui.screenshot(join(reportDir, 'cf-failure.png')).catch(() => {});
    throw error;
  } finally {
    fixture?.close();
    if (fixture) await writeFile(join(reportDir, 'cf-requests.json'), JSON.stringify(fixture.requests, null, 2));
    if (udid && !process.env.E2E_KEEP_DEVICE) {
      await command('xcrun', ['simctl', 'shutdown', udid]).catch(() => {});
      await command('xcrun', ['simctl', 'delete', udid]);
    }
    await rm(scratch, { recursive: true, force: true });
  }
});

caseTest('nezha-widget', { timeout: 900_000 }, async t => {
  const scratch = await mkdtemp(join(tmpdir(), 'nodeseek-nezha-e2e-'));
  let fixture, udid, ui;
  try {
    const app = await signedBuild();
    fixture = await startKomariFixture(scratch, { nzOnly: true });
    udid = await command('xcrun', ['simctl', 'create', 'NodeSeek 哪吒 E2E ' + Date.now(), 'com.apple.CoreSimulator.SimDeviceType.iPhone-17e']);
    ui = simulator(udid);
    await command('xcrun', ['simctl', 'bootstatus', udid, '-b'], { timeout: 120_000 });
    await ui.simctl('keychain', udid, 'add-root-cert', fixture.ca);
    await command('xcrun', ['simctl', 'install', udid, app], { timeout: 120_000 });
    await ui.prepareAutomation();
    const readWidget = await compileWidgetReader(scratch);
    console.log('哪吒 E2E · 添加公开面板');
    await ui.openEditor('new');
    await ui.tap(await ui.waitID('probe-editor-type'));
    await ui.tap(await ui.waitLabel(['哪吒', 'Nezha'], 'Button'));
    await ui.typeInto('probe-editor-url', fixture.nezha.url);
    fixture.nezha.private = true;
    await ui.tap(await ui.waitID('probe-editor-connection'));
    await ui.waitLabel(['连接失败，点按重试'], 'StaticText');
    await ui.screenshot(join(reportDir, 'nz-private.png'));
    assert.equal(fixture.requests.filter(r => r.path === '/api/v1/server-group').length, 1);
    fixture.nezha.private = false;
    await ui.tap(await ui.waitID('probe-editor-connection'));
    await ui.saveEditor();
    const card = await waitFor(() => ui.find(node => node.AXLabel?.includes('HK-01') &&
      node.AXLabel.includes('CU-HK') && node.AXLabel.includes('28 ms')), '未显示哪吒线路');
    await ui.screenshot(join(reportDir, 'nz-card.png'));
    await ui.tap(card);
    await delay(1200);
    await command('axe', ['swipe', '--udid', udid, '--start-x', '185', '--start-y', '704',
      '--end-x', '185', '--end-y', '380', '--duration', '0.7']);
    await waitFor(() => ui.find(node => node.AXLabel?.includes('CU-HK') && node.AXLabel.includes('最近区间')),
      '详情缺少区间均值');
    await waitFor(() => ui.find(node => node.AXLabel?.includes('CPU') && /55([.,]0)?\s*%/.test(node.AXLabel)),
      'CPU 趋势没有显示最近一小时的峰值');
    await delay(600);
    await ui.screenshot(join(reportDir, 'nz-detail.png'));
    await ui.simctl('terminate', udid, bundle);
    await ui.addWidget('attention');
    const widget = await waitFor(() => ui.find(node => node.AXLabel === 'NS Connect' && node.frame.width > width * 0.8),
      '未找到长条组件');
    const screenshot = async name => {
      const png = join(reportDir, name + '.png');
      await ui.screenshot(png);
      return (await readWidget(png, widget.frame)).map(row => row.text).join(' / ');
    };
    await waitFor(async () => (await screenshot('nz-default')).includes('HK-01'), '桌面未展示哪吒节点');
    await waitFor(async () => /93\s*%/.test(await screenshot('nz-default')), '未显示组件独立获取的 CPU');
    assert.ok(fixture.requests.some(item => item.fromWidget && item.closed && item.frames === 1));
    t.diagnostic(await screenshot('nz-default'));
    assert.ok(!fixture.requests.some(item => item.fromWidget && item.path.endsWith('/service')));
    await selectRoute(ui, widget, readWidget, 'nz');
    await waitFor(async () => /165\s*ms/i.test(await screenshot('nz-selected')), '未显示桌面线路读数');
    assert.ok(fixture.requests.some(item => item.fromWidget && item.path === '/api/v1/server/1/service'));
    t.diagnostic(await screenshot('nz-selected'));
  } catch (error) {
    if (ui) await ui.screenshot(join(reportDir, 'nz-failure.png')).catch(() => {});
    throw error;
  } finally {
    fixture?.close();
    if (fixture) await writeFile(join(reportDir, 'nz-requests.json'), JSON.stringify(fixture.requests, null, 2));
    if (udid && !process.env.E2E_KEEP_DEVICE) {
      await command('xcrun', ['simctl', 'shutdown', udid]).catch(() => {});
      await command('xcrun', ['simctl', 'delete', udid]);
    }
    await rm(scratch, { recursive: true, force: true });
  }
});

caseTest('nezha-widget-private', { timeout: 900_000 }, async t => {
  const scratch = await mkdtemp(join(tmpdir(), 'nodeseek-nezha-e2e-'));
  let fixture, udid, ui;
  try {
    const app = await signedBuild();
    fixture = await startKomariFixture(scratch, { nzOnly: true });
    udid = await command('xcrun', ['simctl', 'create', 'NodeSeek 哪吒 E2E ' + Date.now(), 'com.apple.CoreSimulator.SimDeviceType.iPhone-17e']);
    ui = simulator(udid);
    await command('xcrun', ['simctl', 'bootstatus', udid, '-b'], { timeout: 120_000 });
    await ui.simctl('keychain', udid, 'add-root-cert', fixture.ca);
    await command('xcrun', ['simctl', 'install', udid, app], { timeout: 120_000 });
    await ui.prepareAutomation();
    fixture.secureNezha();
    await ui.openEditor('new');
    await ui.tap(await ui.waitID('probe-editor-type'));
    await ui.tap(await ui.waitLabel(['哪吒', 'Nezha'], 'Button'));
    await ui.typeInto('probe-editor-url', fixture.nezha.url);
    await ui.typeInto('probe-editor-api-key', fixture.nezha.key);
    await delay(1200);
    assert.equal(fixture.requests.length, 0, '令牌输入期间禁止自动请求');
    await ui.tap(await ui.waitID('probe-editor-connection'));
    await ui.saveEditor();
    const container = await ui.simctl('get_app_container', udid, bundle, group);
    const prefs = join(container, 'Library/Preferences', group + '.plist');
    async function snapshot() {
      const raw = await command('python3', ['-c', snapshotReader, prefs]);
      return JSON.parse(raw)[fixture.nezha.url];
    }
    await waitFor(async () => (await snapshot())?.statuses[0]?.cpu === 39, 'App 未保存私有快照');
    assert.ok(!(await readFile(prefs)).includes(fixture.nezha.key));
    await ui.simctl('terminate', udid, bundle);
    const after = fixture.requests.length;
    await ui.addWidget('single');
    await waitFor(() => fixture.requests.slice(after).some(r => r.fromWidget && r.auth === 'valid' &&
      r.path === '/api/v1/server'), '单台小组件未独立使用共享令牌');
    await waitFor(async () => (await snapshot())?.statuses[0]?.cpu === 86, '单台小组件未刷新数据');
    await ui.screenshot(join(reportDir, 'nz-pat-widget.png'));
    fixture.secureNezha();
    const failures = () => fixture.requests.filter(item => item.http === 401).length;
    await ui.openProbeList(() => failures() > 0);
    await delay(12000);
    assert.equal(failures(), 1, '撤销后仍自动请求');
    assert.ok(fixture.requests.every(r => r.auth !== 'missing' && !r.keyInURL && r.path !== '/api/v1/ws/server'));
    const revoked = await ui.describe();
    assert.ok(revoked.some(node => node.AXLabel?.includes('连接失败')));
    assert.ok(!revoked.some(node => node.AXLabel?.includes('在线 1 台')), '撤销后仍把缓存节点当作在线');
    await ui.screenshot(join(reportDir, 'nz-revoked.png'));
    t.diagnostic('共享凭据可读取，撤销后无重复请求');
  } catch (error) {
    if (ui) await ui.screenshot(join(reportDir, 'nz-pat-failure.png')).catch(() => {});
    throw error;
  } finally {
    fixture?.close();
    if (fixture) await writeFile(join(reportDir, 'nz-pat-requests.json'), JSON.stringify(fixture.requests, null, 2));
    if (udid && !process.env.E2E_KEEP_DEVICE) {
      await command('xcrun', ['simctl', 'shutdown', udid]).catch(() => {});
      await command('xcrun', ['simctl', 'delete', udid]);
    }
    await rm(scratch, { recursive: true, force: true });
  }
});
