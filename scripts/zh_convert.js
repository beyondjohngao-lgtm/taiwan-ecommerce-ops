#!/usr/bin/env node
/* 简体中文 → 台湾正体（OpenCC cn→twp）+ 台湾惯用术语覆盖。
 *
 * 用法:
 *   node zh_convert.js --json <candidates.json> [--out <candidates_zh.json>]
 *       读候选段 JSON，给每条填 "zh"，打印对照表，写回（默认 out = 输入名加 _zh）
 *   node zh_convert.js "文本1" "文本2" ...
 *       每条参数一行，输出转换结果（每行一条）
 *   node zh_convert.js --file lines.txt [--out lines_zh.txt]
 *       每行一条原文 → 每行一条译文
 *
 * 依赖: 本目录 vendor/opencc/full.js（opencc-js 1.4.2，已内置，无需 npm install）。
 * 术语覆盖表见文件底部 POST 数组；有歧义的词（如「质量」可能是物理质量）只警告不自动改，见 AMBIGUOUS。
 */
'use strict';
const fs = require('fs');
const path = require('path');
const OpenCC = require(path.join(__dirname, 'vendor', 'opencc', 'full.js'));

const twp = OpenCC.Converter({ from: 'cn', to: 'twp' });

// twp 转换后仍不符合台湾惯用语的词 → 强制替换（按此顺序执行）
const POST = [
  [/顯示屏/g, '顯示器'],
  [/英寸/g, '吋'],
  [/螺絲刀/g, '螺絲起子'],
  [/螺母/g, '螺帽'],
  [/膨脹螺絲/g, '壁虎'],
  [/膨脹管/g, '壁虎'],
  [/優盤/g, '隨身碟'],
  [/物流單/g, '託運單'],
  [/攝像頭/g, '攝影機'],
  [/質量/g, '品質'],
  [/擰/g, '鎖'],
  [/錘/g, '槌'],
];

// 有歧义，只提醒、不自动改（改法看语境）
const AMBIGUOUS = [
  [/质量/, '「质量」：质量/品质（物理质量）→ 保持「質量」；商品品质 → 「品質」'],
  [/摄像头/, '「摄像头」：網路攝影機 / 鏡頭，按语境选'],
  [/屏/, '「屏」：屏幕→螢幕；横竖屏→橫豎屏；显示屏→顯示器'],
  [/英寸|\d+\s*寸/, '数字+寸/英寸：屏幕尺寸台湾写「吋」（如 26-80吋），需手动改'],
];

function toTW(s) {
  let out = twp(s);
  for (const [re, rep] of POST) out = out.replace(re, rep);
  return out;
}

function warnings(src) {
  const w = [];
  for (const [re, msg] of AMBIGUOUS) if (re.test(src)) w.push(msg);
  return w;
}

function main() {
  const argv = process.argv.slice(2);
  if (!argv.length) {
    console.log('usage: node zh_convert.js --json <candidates.json> [--out out.json] | "text"... | --file lines.txt');
    process.exit(0);
  }
  if (argv[0] === '--json') {
    const inp = argv[1];
    let outp = inp.replace(/\.json$/, '') + '_zh.json';
    const oi = argv.indexOf('--out');
    if (oi > 0 && argv[oi + 1]) outp = argv[oi + 1];
    const d = JSON.parse(fs.readFileSync(inp, 'utf8'));
    const list = d.candidates || d;
    const width = Math.max(...list.map(c => [...c.text].length), 4);
    console.log('id    ' + '简体原文'.padEnd(width) + '  →  台湾正体');
    console.log('-'.repeat(60));
    for (const c of list) {
      c.zh = toTW(c.text);
      const pad = [...c.text].length;
      console.log(c.id.padEnd(6) + c.text + ' '.repeat(Math.max(1, width - pad + 2)) + '→  ' + c.zh);
      for (const w of warnings(c.text)) console.log('      ⚠ ' + w);
    }
    fs.writeFileSync(outp, JSON.stringify(d, null, 1), 'utf8');
    console.log('\n已写入: ' + outp + '（共 ' + list.length + ' 条；请逐条人工核对用词与同形字）');
  } else if (argv[0] === '--file') {
    const inp = argv[1];
    let outp = null;
    const oi = argv.indexOf('--out');
    if (oi > 0) outp = argv[oi + 1];
    const lines = fs.readFileSync(inp, 'utf8').split(/\r?\n/).filter(l => l.length);
    const res = lines.map(l => {
      const z = toTW(l);
      for (const w of warnings(l)) console.error('⚠ ' + w);
      return z;
    });
    if (outp) fs.writeFileSync(outp, res.join('\n') + '\n', 'utf8');
    else console.log(res.join('\n'));
  } else {
    for (const s of argv) {
      const z = toTW(s);
      for (const w of warnings(s)) console.error('⚠ ' + w);
      console.log(z);
    }
  }
}

main();
