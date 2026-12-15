"""在指定 iOS 模拟器上，用触摸滚动重放帖子详情的 GIF 预取崩溃。"""
import argparse
import os
from pathlib import Path
import subprocess
import time
from uuid import uuid4


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("simulator_id", help="xcrun simctl list devices 中的设备 UDID")
    parser.add_argument("--square-control", action="store_true", help="使用与占位比例一致的方形 GIF 对照")
    args = parser.parse_args()
    device = args.simulator_id
    run_id = uuid4().hex
    env = dict(os.environ, TEST_RUNNER_NODESEEK_STICKER_REPLAY=run_id)
    env["TEST_RUNNER_NODESEEK_SQUARE_GIF"] = "1" if args.square_control else "0"
    root = Path(__file__).resolve().parents[2]
    command = ["make", "xcode-test-class", "TEST=DetailCachedStickerRegressionTests",
               f"SIMULATOR_ID={device}"]
    with subprocess.Popen(command, cwd=root, env=env) as tests:
        ready = None
        while tests.poll() is None:
            container = subprocess.run(
                ["xcrun", "simctl", "get_app_container", device, "com.mistj.nodeseek", "data"],
                capture_output=True, text=True,
            )
            if container.returncode == 0:
                candidate = Path(container.stdout.strip()) / "tmp" / ("sticker-replay-" + run_id)
                if candidate.is_file():
                    ready = candidate
                    break
            time.sleep(0.5)
        if ready is None:
            print("测试未进入手势重放阶段。", flush=True)
            return tests.wait() or 1
        pid = int(ready.read_text())
        try:
            for _ in range(12):
                if not ready.exists() or tests.poll() is not None:
                    break
                try:
                    os.kill(pid, 0)
                except ProcessLookupError:
                    break
                subprocess.run(["axe", "swipe", "--udid", device, "--start-x", "175",
                                "--start-y", "240", "--end-x", "175", "--end-y", "550",
                                "--duration", "0.6"], check=True, timeout=20)
                time.sleep(0.2)
        finally:
            ready.unlink(missing_ok=True)
        return tests.wait()


if __name__ == "__main__":
    raise SystemExit(main())
