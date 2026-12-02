"""Apply the LanBridge hook to the official 3x-ui v3.12.0 source tree."""

import argparse
from pathlib import Path
import shutil


def replace(path, before, after):
    current = path.read_text(encoding="utf-8")
    if current.count(after) == 1:
        return
    if current.count(before) != 1:
        raise ValueError(f"Cannot apply the version-pinned hook in {path}")
    path.write_text(current.replace(before, after, 1), encoding="utf-8")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("upstream", type=Path, help="Extracted official 3x-ui v3.12.0 source")
    args = parser.parse_args()
    service = args.upstream / "internal" / "web" / "service"
    replace(
        service / "xray.go",
        "\treturn xrayConfig, nil\n}",
        "\treturn mergeLanBridgeConfig(xrayConfig)\n}",
    )
    shutil.copyfile(Path(__file__).with_name("lanbridge.go"), service / "lanbridge.go")
    xray = args.upstream / "internal" / "xray"
    process = xray / "process.go"
    replace(process,
            'exec.CommandContext(ctx, GetBinaryPath(), "-version")',
            'exec.CommandContext(ctx, lanBridgeRuntimeBinary(), "-version")')
    replace(process,
            'exec.CommandContext(context.Background(), GetBinaryPath(), "-c", configPath)',
            'exec.CommandContext(context.Background(), lanBridgeRuntimeBinary(), "-c", configPath)')
    replace(process,
            "\tattachChildLifetime(cmd)\n\tdone := make(chan struct{})",
            "\tattachChildLifetime(cmd)\n"
            "\tif p.managed {\n"
            "\t\tif err := reportLanBridgePID(cmd.Process.Pid); err != nil {\n"
            "\t\t\t_ = cmd.Process.Kill()\n"
            "\t\t\t_ = cmd.Wait()\n"
            "\t\t\treturn err\n"
            "\t\t}\n"
            "\t}\n"
            "\tdone := make(chan struct{})")
    shutil.copyfile(Path(__file__).with_name("runtime.go"), xray / "lanbridge_runtime.go")


if __name__ == "__main__":
    main()
