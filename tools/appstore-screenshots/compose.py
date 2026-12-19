#!/usr/bin/env python3
"""合成 App Store 截图：打码模拟器原图，套标题和机身，输出商店要求尺寸的 JPG。

用法（在仓库根目录）：
    python3 tools/appstore-screenshots/compose.py --device iphone --locale zh-Hans --out fastlane/screenshots/zh-Hans --raw <原图目录>
    python3 tools/appstore-screenshots/compose.py --device iphone --locale zh-Hant --out fastlane/screenshots/zh-Hant

设备：iphone 用 iPhone 18 Pro Max 模拟器原图（1320×2868），输出 1290×2796；
      ipad 用 iPad Pro 13-inch (M5) 模拟器原图（2064×2752），输出 2064×2752，文件名带 ipad- 前缀。
<原图目录> 需包含：
    home-light.png / home-dark.png  同一位置的首页列表，分别在浅色和深色外观下截取
    probe.png    探针列表（数据来自 fake_komari.py 演示面板）
    widgets.png  iPhone 桌面：左上资源总览小组件，下面依次是热榜中号、需要关注中号。iPad 复用这三个实拍组件。
    nq.png       NQ 测评帖详情
    hot.png      热榜页
    dm.png       使用虚构账号和消息的私信会话，截图前隐藏调试提示
首页按分隔线自动给每行的头像和用户名打码，深色首页沿用浅色的打码区域；热榜按灰色作者行找用户名；
其余页面的打码区域按这批原图手工标定，重拍后位置会变，需要同步调整 BLUR_BOXES。
不传 --raw 时直接用 raw/<设备>/ 里已打码的图。本次两种文案共用简体中文界面实拍图。
"""

import argparse
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

from PIL import Image, ImageFilter

from stitch_list import separators

ROOT = Path(__file__).resolve().parent
REPO = ROOT.parents[1]
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"

# 帖子列表的行内布局：分区栏下沿、头像相对行顶的区域、用户名起始 x、用户名和浏览数图标之间的最小空隙、悬浮底栏上沿
LIST_LAYOUT = {
    "iphone": {"top": 300, "avatar": (40, 20, 210, 172), "text_x": 222, "gap": 20, "bottom": 2620},
    "ipad": {"top": 139, "avatar": (24, 10, 136, 119), "text_x": 146, "gap": 14, "bottom": 2752},
}

# 热榜行：头像所在的 x 范围、用户名起点
HOT_LAYOUT = {
    "iphone": {"avatar_x": (140, 192), "name_x": 200, "gap": 18},
    "ipad": {"avatar_x": (92, 140), "name_x": 146, "gap": 14},
}

# 头像和用户名，坐标基于各设备原图
BLUR_BOXES = {
    "iphone": {
        "nq": [(48, 592, 172, 720), (195, 628, 430, 684)],
        "dm": [(1184, y - 56, 1293, y + 56) for y in (812, 1248, 1700, 2076)],
    },
    "ipad": {
        "nq": [(28, 286, 116, 370), (126, 300, 276, 354)],
        "dm": [],
    },
}

# 从桌面截图裁出的小组件：(左, 上, 右, 下)
WIDGET_CROPS = {
    "iphone": {
        "rings": (97, 287, 620, 810),
        "hot": (97, 939, 1223, 1463),
        "attention": (97, 1591, 1223, 2115),
    },
}

# 页面按 CSS 像素排版，再按倍率截图得到商店尺寸
DEVICES = {
    "iphone": {"size": (430, 932), "scale": 3, "prefix": ""},
    "ipad": {"size": (1032, 1376), "scale": 2, "prefix": "ipad-"},
}


def name_line(im, top, bottom, text_x, gap, dark=False):
    """一行帖子里最下面一行文字就是用户名那一行；用户名到浏览数图标之间有一段空白。"""
    px = im.load()

    def inked(x, y):
        total = sum(px[x, y])
        return total > 200 if dark else total < 690

    band_bottom = next((y for y in range(bottom - 2, top, -1)
                        if any(inked(x, y) for x in range(text_x, text_x + 500, 2))), None)
    if band_bottom is None:
        return None
    band_top = band_bottom
    while band_top > top and any(inked(x, band_top - 1) for x in range(text_x, text_x + 500, 2)):
        band_top -= 1
    x_end, blank = text_x, 0
    for x in range(text_x, text_x + 800):
        if any(inked(x, y) for y in range(band_top, band_bottom + 1)):
            x_end, blank = x, 0
        elif x_end > text_x:
            blank += 1
            if blank >= gap:
                break
    return (text_x - 8, band_top - 8, x_end + 10, band_bottom + 8)


def list_boxes(im, device):
    layout = LIST_LAYOUT[device]
    width, height = im.size
    bottom_edge = min(height, layout["bottom"])
    seps = [s for s in separators(im) if layout["top"] <= s[0] < bottom_edge]
    tops = [layout["top"]] + [s[1] + 1 for s in seps]
    bottoms = [s[0] for s in seps] + [bottom_edge]
    ax0, ay0, ax1, ay1 = layout["avatar"]
    boxes = []
    for top, bottom in zip(tops, bottoms):
        if bottom - top < ay1 - ay0:
            continue
        boxes.append((ax0, top + ay0, ax1, min(top + ay1, bottom)))
        name = name_line(im, top, bottom, layout["text_x"], layout["gap"])
        if name:
            boxes.append(name)
    return boxes


def hot_boxes(im, device):
    """热榜每行标题下面是灰色的作者行：按灰色文字找到这一行，打码左侧头像和用户名。

    不按头像找，因为头像加载失败时那一格是空白。"""
    layout = HOT_LAYOUT[device]
    px = im.load()
    x0, x1 = layout["avatar_x"]
    name_x = layout["name_x"]

    def gray(x, y):
        r, g, b = px[x, y]
        return 250 < r + g + b < 560 and max(r, g, b) - min(r, g, b) < 24

    def inked(x, y):
        return sum(px[x, y]) < 700

    def black(x, y):
        return sum(px[x, y]) < 200

    # 跳过顶部的「近 2 小时热门」说明行；标题是黑字，边缘的灰色抗锯齿不算作者行
    runs, start = [], None
    start_y, margin = (240, 0) if device == "ipad" else (420, 200)
    for y in range(start_y, im.size[1] - margin):
        xs = range(name_x, name_x + 300, 2)
        hit = sum(gray(x, y) for x in xs) >= 3 and not any(black(x, y) for x in xs)
        if hit and start is None:
            start = y
        elif not hit and start is not None:
            if 18 <= y - start <= 70:
                runs.append((start, y))
            start = None
    boxes = []
    for top, bottom in runs:
        mid = (top + bottom) // 2
        boxes.append((x0 - 6, mid - 32, x1 + 6, mid + 32))
        x_end, blank = name_x, 0
        for x in range(name_x, name_x + 700):
            if any(inked(x, y) for y in range(top, bottom)):
                x_end, blank = x, 0
            elif x_end > name_x:
                blank += 1
                if blank >= layout["gap"]:
                    break
        boxes.append((name_x - 6, top - 8, x_end + 8, bottom + 8))
    return boxes


def pixelate(src: Path, dst: Path, boxes):
    im = Image.open(src).convert("RGB")
    if callable(boxes):
        boxes = boxes(im)
    for box in boxes:
        region = im.crop(box)
        w, h = region.size
        region = region.resize((max(1, w // 12), max(1, h // 12)), Image.BILINEAR)
        region = region.resize((w, h), Image.NEAREST).filter(ImageFilter.GaussianBlur(4))
        im.paste(region, box[:2])
    im.save(dst, quality=92)


def prepare_raw(raw: Path, out: Path, device: str):
    """打码后存进 raw/<设备>/，之后合成只用打码后的图。"""
    light_boxes = list_boxes(Image.open(raw / "home-light.png").convert("RGB"), device)
    pixelate(raw / "home-light.png", out / "home-light.jpg", light_boxes)
    pixelate(raw / "home-dark.png", out / "home-dark.jpg", light_boxes)
    pixelate(raw / "hot.png", out / "hot.jpg", lambda im: hot_boxes(im, device))
    for key, boxes in BLUR_BOXES[device].items():
        pixelate(raw / f"{key}.png", out / f"{key}.jpg", boxes)
    pixelate(raw / "probe.png", out / "probe.jpg", [])
    if device == "ipad":
        return
    desktop = Image.open(raw / "widgets.png").convert("RGB")
    for key, box in WIDGET_CROPS[device].items():
        desktop.crop(box).save(out / f"widget-{key}.png")


def chicken_leg_path():
    svg = (REPO / "nodeseek/Resources/Assets.xcassets/ChickenLeg.symbolset/ChickenLeg.svg").read_text()
    group = svg[svg.index('id="Regular-M"'):]
    return re.search(r'<path d="([^"]+)"', group).group(1)


ICON = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">{}</svg>'
ICONS = {
    "checkin": f'<svg viewBox="-52 -88 102 102"><path fill="currentColor" d="{chicken_leg_path()}"/></svg>',
    "follow": ICON.format('<path d="M12 3l2.6 5.6 6 .7-4.5 4.1 1.2 6L12 16.4 6.7 19.4l1.2-6L3.4 9.3l6-.7z"/>'),
    "collection": ICON.format('<path d="M6 3h12v18l-6-4-6 4z"/>'),
    "mail": ICON.format('<rect x="3" y="5" width="18" height="14" rx="2"/><path d="M3 7l9 6 9-6"/>'),
    "image": ICON.format('<rect x="3" y="4" width="18" height="16" rx="3"/><circle cx="9" cy="10" r="2"/><path d="M21 16l-5-5-9 9"/>'),
    "sticker": ICON.format('<circle cx="12" cy="12" r="9"/><path d="M8.5 14.5a4 4 0 0 0 7 0"/><path d="M9 9.5h.01M15 9.5h.01"/>'),
    "accounts": ICON.format('<circle cx="9" cy="8" r="3"/><path d="M3 20a6 6 0 0 1 12 0"/><path d="M16 4a3 3 0 0 1 0 6M21 20a6 6 0 0 0-4-5.6"/>'),
    "code": ICON.format('<path d="M8 7l-5 5 5 5M16 7l5 5-5 5M14 4l-4 16"/>'),
}

HOT_CREDIT = {
    "zh-Hans": "榜单数据由「NodeSeek 热榜插件」@xiaohao 提供，感谢",
    "zh-Hant": "榜單資料由「NodeSeek 熱榜插件」@xiaohao 提供，感謝",
}

COPY = {
    "zh-Hans": {
        "cards": [
            ("MJJ 的<em>口袋论坛</em><br>刷 NS 更顺手", "开源客户端，浅色深色随手切"),
            ("服务器状态<br>桌面<em>就知道</em>", "支持 Komari 等探针，小组件实时盯"),
            ("NQ 测评报告<br>手机上<em>也看得清</em>", "新 SVG 引擎 · 基本信息 · IP 质量 · 回程"),
            ("今天什么最火<br>热榜<em>一眼看完</em>", "实时 / 日榜 / 周榜，桌面也能放"),
            ("私信<br><em>原生</em>聊天", "表情、图片随手发，对方读没读一看便知"),
            ("小细节<br>都<em>替你想到了</em>", "签到、收藏、邮箱，顺手的事都包了"),
        ],
        "features": [
            ("checkin", "自动签到", "多账号依次签到"),
            ("follow", "特别关注", "关键词彩色高亮"),
            ("collection", "收藏分类", "iCloud 同步整理"),
            ("mail", "seek.li 邮箱", "验证码一键复制"),
            ("image", "NodeImage", "回帖一键传图"),
            ("sticker", "表情贴纸", "帖子私信都能用"),
            ("accounts", "多账号", "一键切换"),
            ("code", "开源透明", "代码全公开"),
        ],
    },
    "zh-Hant": {
        "cards": [
            ("MJJ 的<em>口袋論壇</em><br>刷 NS 更順手", "開源客戶端，淺色深色隨手切"),
            ("伺服器狀態<br>桌面<em>就知道</em>", "支援 Komari 等探針，小工具即時盯"),
            ("NQ 測評報告<br>手機上<em>也看得清</em>", "新 SVG 引擎 · 基本資訊 · IP 品質 · 回程"),
            ("今天什麼最火<br>熱榜<em>一眼看完</em>", "即時 / 日榜 / 週榜，桌面也能放"),
            ("私訊<br><em>原生</em>聊天", "表情、圖片隨手傳，對方讀沒讀一看便知"),
            ("小細節<br>都<em>替你想到了</em>", "簽到、收藏、信箱，順手的事都包了"),
        ],
        "features": [
            ("checkin", "自動簽到", "多帳號依序簽到"),
            ("follow", "特別關注", "關鍵字彩色標示"),
            ("collection", "收藏分類", "iCloud 同步整理"),
            ("mail", "seek.li 信箱", "驗證碼一鍵複製"),
            ("image", "NodeImage", "回帖一鍵傳圖"),
            ("sticker", "表情貼紙", "貼文私訊都能用"),
            ("accounts", "多帳號", "一鍵切換"),
            ("code", "開源透明", "程式碼全公開"),
        ],
    },
}

CSS = """
*{box-sizing:border-box}
html,body{margin:0;width:var(--w);height:var(--h);overflow:hidden}
body{font-family:-apple-system,"PingFang SC","PingFang TC",sans-serif}
.card{width:var(--w);height:var(--h);position:relative;display:flex;flex-direction:column;align-items:center;background:#f6f7f8;color:#1a1f24;overflow:hidden}
.card::after{content:"";position:absolute;left:40px;top:44px;width:36px;height:6px;border-radius:3px;background:#14b8a6;transform:skewX(-25deg)}
.t{margin-top:64px;font-size:40px;font-weight:800;letter-spacing:1px;text-align:center;line-height:1.25}
.t em{font-style:normal;color:#14b8a6}
.s{margin-top:12px;font-size:20px;opacity:.75;text-align:center}
.s small{display:block;margin-top:8px;font-size:13px;opacity:.75}
.phone{position:absolute;top:250px;width:340px;height:740px;border-radius:52px;border:10px solid #111;background:#111;overflow:hidden;box-shadow:0 20px 50px rgba(0,0,0,.25)}
.phone::before{content:"";position:absolute;top:8px;left:50%;transform:translateX(-50%);width:92px;height:27px;border-radius:14px;background:#000;z-index:1}
.phone img{width:100%;display:block}
.phone.pair{width:270px;height:588px;border-radius:42px;border-width:8px}
.phone.pair::before{width:74px;height:22px;top:6px}
.phone.back{left:22px;top:262px}
.phone.front{right:22px;top:330px;border-color:#3a4048;z-index:3;box-shadow:0 24px 60px rgba(0,0,0,.35)}
.phone.left{left:24px}
.widget{position:absolute;z-index:4;border-radius:22px;box-shadow:0 14px 34px rgba(0,0,0,.22);display:block}
.grid{position:absolute;top:240px;left:28px;right:28px;display:grid;grid-template-columns:1fr 1fr;gap:14px}
.f{background:#fff;border-radius:20px;padding:18px 16px;box-shadow:0 2px 10px rgba(0,0,0,.05)}
.f .e{width:32px;height:32px;color:#14b8a6}
.f .e svg{width:100%;height:100%}
.f b{display:block;font-size:19px;margin-top:10px;color:#1a1f24}
.f span{font-size:14px;color:#6b7280}
.f.hl{background:#1a1f24}
.f.hl b{color:#fff}
.f.hl span{color:#9ca3af}
"""

# iPad 画布更宽，放大字号，机身换成 4:3 平板比例
IPAD_CSS = """
.card::after{left:72px;top:72px;width:56px;height:9px}
.t{margin-top:110px;font-size:68px;line-height:1.2}
.s{margin-top:20px;font-size:32px}
.s small{font-size:22px}
.phone{top:390px;width:860px;height:1146px;border-radius:44px;border-width:18px}
.phone::before{display:none}
.phone.pair{width:720px;height:952px;border-radius:40px;border-width:15px}
.phone.back{left:42px;top:386px}
.phone.front{right:42px;top:526px}
.phone.left{left:48px;top:370px}
.phone.chat{top:370px;width:716px;height:944px}
.phone.hot{width:972px;left:30px;top:470px;height:1290px}
.widget{border-radius:42px;box-shadow:0 18px 54px rgba(0,0,0,.23)}
.widget[src="widget-rings.png"]{right:44px!important;top:570px!important;width:286px!important}
.widget[src="widget-attention.png"]{right:44px!important;top:900px!important;width:570px!important}
.widget[src="widget-hot.png"]{right:48px!important;top:1010px!important;width:640px!important}
.grid{top:375px;left:92px;right:92px;gap:24px}
.f{border-radius:32px;padding:30px 36px}
.f .e{width:60px;height:60px}
.f b{font-size:36px;margin-top:16px}
.f span{font-size:26px}
"""


def phone(img, extra=""):
    return f'<div class="phone {extra}"><img src="{img}"></div>'


def home_pair(copy):
    return phone("home-light.jpg", "pair back") + phone("home-dark.jpg", "pair front")


def probe_widgets(copy):
    return (phone("probe.jpg", "left")
            + '<img class="widget" src="widget-rings.png" style="right:14px;top:520px;width:150px">'
            + '<img class="widget" src="widget-attention.png" style="right:14px;top:690px;width:300px">')


def hot_with_widget(copy):
    return (phone("hot.jpg", "left hot")
            + '<img class="widget" src="widget-hot.png" style="right:14px;top:680px;width:320px">')


def feature_grid(copy):
    features = copy["features"]
    cells = "".join(
        f'<div class="f{" hl" if i == len(features) - 1 else ""}"><div class="e">{ICONS[key]}</div><b>{name}</b><span>{desc}</span></div>'
        for i, (key, name, desc) in enumerate(features)
    )
    return f'<div class="grid">{cells}</div>'


# (文件名, 主体)
CARDS = [
    ("01-home", home_pair),
    ("02-probe", probe_widgets),
    ("03-nq-report", lambda copy: phone("nq.jpg")),
    ("04-hot", hot_with_widget),
    ("05-dm", lambda copy: phone("dm.jpg", "chat")),
    ("06-features", feature_grid),
]


def render(index, device, locale, workdir: Path, out_dir: Path):
    copy = COPY[locale]
    name, body = CARDS[index]
    title, subtitle = copy["cards"][index]
    if name == "04-hot":
        subtitle += f"<small>{HOT_CREDIT[locale]}</small>"
    if device == "ipad":
        title = title.replace("手机上", "平板上").replace("手機上", "平板上")
    config = DEVICES[device]
    (w, h), scale = config["size"], config["scale"]
    css = f":root{{--w:{w}px;--h:{h}px}}" + CSS + (IPAD_CSS if device == "ipad" else "")
    html = (
        f'<!doctype html><html><head><meta charset="utf-8"><style>{css}</style></head><body>'
        f'<div class="card"><div class="t">{title}</div><div class="s">{subtitle}</div>{body(copy)}</div>'
        "</body></html>"
    )
    page = workdir / f"{name}.html"
    page.write_text(html)
    png = workdir / f"{name}.png"
    subprocess.run(
        [CHROME, "--headless=new", "--disable-gpu", "--hide-scrollbars", f"--force-device-scale-factor={scale}",
         "--allow-file-access-from-files", f"--window-size={w},{h}", f"--screenshot={png}", page.as_uri()],
        check=True, capture_output=True,
    )
    im = Image.open(png).convert("RGB")
    assert im.size == (w * scale, h * scale), f"{name} 尺寸异常：{im.size}"
    filename = f"{config['prefix']}{name}.jpg"
    im.save(out_dir / filename, quality=92)
    return filename


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--device", choices=DEVICES, default="iphone")
    parser.add_argument("--locale", choices=COPY, default="zh-Hans")
    parser.add_argument("--raw", type=Path, help="未打码的模拟器原图目录")
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--only", nargs="*", help="只输出这些卡片，如 01-home 02-probe")
    args = parser.parse_args()

    raw_dir = ROOT / "raw" / args.device
    raw_dir.mkdir(parents=True, exist_ok=True)
    if args.raw:
        prepare_raw(args.raw, raw_dir, args.device)

    args.out.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as tmp:
        workdir = Path(tmp)
        for item in raw_dir.iterdir():
            shutil.copy(item, workdir / item.name)
        if args.device == "ipad":
            for name in WIDGET_CROPS["iphone"]:
                shutil.copy(ROOT / "raw" / "iphone" / f"widget-{name}.png", workdir)
        for index, (name, _) in enumerate(CARDS):
            if args.only and name not in args.only:
                continue
            print(f"✓ {render(index, args.device, args.locale, workdir, args.out)}")


if __name__ == "__main__":
    main()
