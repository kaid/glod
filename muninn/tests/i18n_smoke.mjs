// i18n smoke: site language setting switches core/auth/workspace chrome to
// Simplified Chinese, persists in SQLite and sets the public document lang.
import { spawn } from 'node:child_process';
import fs from 'node:fs'; import os from 'node:os'; import path from 'node:path';
import assert from 'node:assert';
const bin = path.resolve(process.argv[2] || './build/app');
const port = 18700 + Math.floor(Math.random() * 80);
const base = `http://127.0.0.1:${port}`;
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'muninn-i18n-'));
const env = { ...process.env, MUNINN_CONFIG: path.join(tmp, 'muninn.toml') };
delete env.MUNINN_LOCALE;
let server = null;
const sleep = ms => new Promise(r => setTimeout(r, ms));
function cookieOf(res) {
  const list = typeof res.headers.getSetCookie === 'function' ? res.headers.getSetCookie() : [res.headers.get('set-cookie') || ''];
  const raw = list.find(x => x && x.includes('muninn_session=')) || '';
  const m = /muninn_session=([^;]+)/.exec(raw);
  return m ? `muninn_session=${m[1]}` : '';
}
async function postForm(p, fields, cookie = '') {
  const body = new URLSearchParams();
  for (const [k, v] of Object.entries(fields)) body.append(k, v);
  const res = await fetch(base + p, { method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded', ...(cookie ? { Cookie: cookie } : {}) }, body: body.toString(), redirect: 'manual' });
  return { res, status: res.status, text: await res.text(), cookie: cookieOf(res) };
}
try {
  server = spawn(bin, [String(port)], { cwd: tmp, env, stdio: 'ignore' });
  for (let i = 0; i < 80; i++) { try { if ((await fetch(base + '/healthz')).ok) break; } catch {} await sleep(100); }
  const setup = await postForm('/setup', { site_name: 'I18n Site', base_url: '', db_path: '', uploads_dir: 'uploads', storage_backend: 'filesystem', s3_endpoint: '', s3_bucket: '', s3_region: '', s3_access_key: '', s3_secret_key: '', s3_prefix: '', admin_username: 'admin', admin_display_name: 'Admin', admin_password: 'secret12' });
  assert.equal(setup.status, 303, 'setup succeeds');
  const cookie = setup.cookie;
  let login = await (await fetch(base + '/login')).text();
  assert(login.includes('Welcome back') && login.includes('Sign in'), 'default locale is English');
  const homeEn = await (await fetch(base + '/')).text();
  assert(homeEn.includes('New chapters') && homeEn.includes('Nothing published yet.'), 'English public theme renders English labels');
  const settings = await fetch(base + '/workspace/settings/general', { headers: { Cookie: cookie } });
  assert.equal(settings.status, 200);
  assert((await settings.text()).includes('Site language'), 'settings general exposes language selector');
  const saved = await postForm('/workspace/settings/general', {
    site_name: 'I18n Site', site_tagline: '', site_description: '', base_url: '',
    comments_enabled: '1', claps_enabled: '1', analytics_enabled: '1', prefetch_enabled: '1',
    registration_mode: 'open', public_theme: 'neobrutalism', locale: 'zh-CN',
  }, cookie);
  assert.equal(saved.status, 303, 'language setting saves');
  assert.equal(saved.res.headers.get('location'), '/workspace/settings/general?saved=1');
  await sleep(1200);
  login = await (await fetch(base + '/login')).text();
  assert(login.includes('欢迎回来') && login.includes('登录') && login.includes('用户名'), 'login page switches to Chinese');
  const register = await (await fetch(base + '/register')).text();
  assert(register.includes('加入 Muninn') && register.includes('创建账号'), 'register page switches to Chinese');
  const home = await (await fetch(base + '/')).text();
  assert(home.includes('<html lang="zh-CN">'), 'public document lang follows site locale');
  assert(home.includes('新章') && home.includes('还没有发布内容') && home.includes('回到顶部 ↑'), 'public theme chrome and home labels switch to Chinese');
  const storySave = await postForm('/workspace/write', { id: '', intent: 'publish', title: 'Theme i18n story', subtitle: '', tags: 'test', body: '<p>Theme i18n body</p>', cover_image: '' }, cookie);
  assert.equal(storySave.status, 303, 'publishing a story for theme i18n');
  const storyPath = storySave.res.headers.get('location');
  assert(storyPath, 'publish redirects to the story editor');
  const storyId = (/[?&]id=(\d+)/.exec(storyPath) || /\/story\/(\d+)/.exec(storyPath) || [])[1];
  assert(storyId, `published story id available: ${storyPath}`);
  const story = await (await fetch(base + `/story/${storyId}`, { headers: { Cookie: cookie } })).text();
  assert(story.includes('回应 (0)') && story.includes('每位读者限一次') && story.includes('收藏'), 'story theme slots switch to Chinese');
  assert(story.includes('还没有回应') && !story.includes('Responses (0)'), 'story comments and actions switch to Chinese');
  const account = await (await fetch(base + '/workspace/account', { headers: { Cookie: cookie } })).text();
  assert(account.includes('账号设置') && account.includes('作者资料') && account.includes('上传头像') && account.includes('保存修改'), 'account settings switch to Chinese');
  const overview = await (await fetch(base + '/workspace/overview', { headers: { Cookie: cookie } })).text();
  assert(overview.includes('工作台') && overview.includes('快速跳转') && overview.includes('系统状态'), 'workspace shell/overview switch to Chinese');
  const general = await (await fetch(base + '/workspace/settings/general', { headers: { Cookie: cookie } })).text();
  assert(general.includes('站点基础设置') && general.includes('站点语言') && general.includes('简体中文'), 'general settings switch to Chinese');
  console.log('i18n smoke: OK');
} finally {
  if (server) server.kill('SIGKILL');
  await sleep(100);
  fs.rmSync(tmp, { recursive: true, force: true });
}
