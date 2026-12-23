#!/bin/bash
# 编译全部 Swift 工具到本 skill 的 bin/ 目录（macOS 必需，需 Xcode Command Line Tools）。
# 用法: bash scripts/build.sh
set -e
DIR="$(cd "$(dirname "$0")" && pwd)"
BIN="$(dirname "$DIR")/bin"
mkdir -p "$BIN"
if ! command -v swiftc >/dev/null 2>&1; then
  echo "找不到 swiftc。请先运行: xcode-select --install  （或装 Xcode）" >&2
  exit 1
fi
for name in probe ocr_timeline render_subtitle grab; do
  echo "编译 $name ..."
  swiftc -O -suppress-warnings "$DIR/$name.swift" -o "$BIN/$name" 2>&1 | grep -E "error" && { echo "编译 $name 失败"; exit 1; } || true
done
echo "完成: $BIN/{probe,ocr_timeline,render_subtitle,grab}"
