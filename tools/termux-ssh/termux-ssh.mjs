#!/usr/bin/env node
// 在 com.termux 应用环境里执行命令。
// 用法: termux-ssh '<shell 命令>'
//
// 配置目录: $TERMUX_SSH_CONFIG，默认 ~/tools/termux-ssh
//   user      Termux 用户名（如 u0_a249，每台设备不同，由 install.sh 探测生成）
//   password  Termux 的 SSH 密码
// 环境变量优先: TERMUX_HOST / TERMUX_PORT / TERMUX_USER / TERMUX_SSH_PASSWORD / TERMUX_SSH_KEY
import { readFileSync, existsSync } from 'node:fs';
import { join } from 'node:path';
import { createRequire } from 'node:module';
import process from 'node:process';

const require = createRequire(import.meta.url);
const { Client } = require('ssh2');

const CFG_DIR = process.env.TERMUX_SSH_CONFIG || join(process.env.HOME || '/tmp', 'tools', 'termux-ssh');
const HOST = process.env.TERMUX_HOST || '127.0.0.1';
const PORT = Number(process.env.TERMUX_PORT || 8022);
const TIMEOUT = Number(process.env.TERMUX_SSH_TIMEOUT || 20000);
const KEY = process.env.TERMUX_SSH_KEY || join(process.env.HOME || '/tmp', '.ssh', 'termux_key');

function readCfg(name) {
  try {
    return readFileSync(join(CFG_DIR, name), 'utf8').trim();
  } catch {
    return '';
  }
}

const USER = process.env.TERMUX_USER || readCfg('user');
const PASSWORD = process.env.TERMUX_SSH_PASSWORD || readCfg('password');

const command = process.argv.slice(2).join(' ');
if (!command) {
  console.error("用法: termux-ssh '<shell 命令>'");
  process.exit(64);
}

function fail(msg, code) {
  console.error(`termux-ssh: ${msg}`);
  process.exit(code ?? 1);
}

if (!USER) {
  fail(`缺少 Termux 用户名：没有 ${join(CFG_DIR, 'user')}，也没有 TERMUX_USER。先运行配置包的 setup.sh。`, 78);
}

const auth = {};
if (PASSWORD) {
  auth.password = PASSWORD;
} else if (existsSync(KEY)) {
  auth.privateKey = readFileSync(KEY);
} else {
  fail(`没有可用的凭据：既没有 ${join(CFG_DIR, 'password')}，也没有 TERMUX_SSH_KEY。`, 78);
}

const conn = new Client();
let settled = false;

const timer = setTimeout(() => {
  if (!settled) {
    settled = true;
    conn.end();
    fail(`连接 ${HOST}:${PORT} 超时。请确认 Termux 里已启动 sshd。`, 124);
  }
}, TIMEOUT);

conn
  .on('ready', () => {
    conn.exec(command, (err, stream) => {
      if (err) {
        settled = true;
        clearTimeout(timer);
        conn.end();
        fail(`执行失败: ${err.message}`);
      }
      let code = 0;
      stream
        .on('close', (exitCode, signal) => {
          settled = true;
          clearTimeout(timer);
          conn.end();
          process.exitCode = typeof exitCode === 'number' ? exitCode : signal ? 137 : 0;
        })
        .on('data', (d) => process.stdout.write(d))
        .stderr.on('data', (d) => process.stderr.write(d));
    });
  })
  .on('error', (err) => {
    if (settled) return;
    settled = true;
    clearTimeout(timer);
    if (err.code === 'ECONNREFUSED') {
      fail(`${HOST}:${PORT} 拒绝连接 —— Termux 的 sshd 没在跑。在 Termux 里执行: sshd`, 69);
    }
    if (err.level === 'client-authentication') {
      fail(`认证失败 —— Termux 里的密码与 ${join(CFG_DIR, 'password')} 不一致，需要重新设置。`, 77);
    }
    fail(`SSH 错误: ${err.message}`, 70);
  })
  .connect({ host: HOST, port: PORT, username: USER, ...auth, readyTimeout: TIMEOUT });
