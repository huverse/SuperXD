// node --test tool/edu_scan_test.mjs，需要 server 的锁定依赖。
import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';

test('扫描指出脚本行列和样本嵌套路径，不回显号码或身份值', () => {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'edu-scan-'));
  const scan = (script, samples) => {
    fs.writeFileSync(path.join(directory, 'index.js'), script);
    fs.writeFileSync(path.join(directory, 'samples/suite.json'), JSON.stringify(samples, null, 2));
    return spawnSync(process.execPath, [new URL('./edu_scan.mjs', import.meta.url).pathname, directory], {encoding: 'utf8'});
  };
  try {
    fs.mkdirSync(path.join(directory, 'samples'));
    fs.writeFileSync(path.join(directory, 'manifest.json'), JSON.stringify({
      schools: [], addressExample: 'https://school.example', network: [
        {origin: '$school', pathPrefix: '/api/', methods: ['GET'], purposes: ['query']},
      ],
    }));
    const script = "const checked = 1;\nconst url = 'https://outside.example/private';\n";
    const badNetwork = scan(script, {});
    assert.equal(badNetwork.status, 1);
    assert.match(badNetwork.stderr, /index.js:2:\d+ network:literal/);
    const sample = {scenarios: [{requests: [{response: {body: JSON.stringify({items: [{name: '2026秋'}]})}}]}]};
    const badName = scan('defineAdapter({});', sample);
    assert.equal(badName.status, 1);
    assert.match(badName.stderr, /samples\/suite.json:\d+:\d+ \$\.scenarios\[0\]\.requests\[0\]\.response\.body<json>\.items\[0\]\.name samples:synthetic-identity/);
    assert.doesNotMatch(badName.stderr, /2026秋/);
    const badPhone = scan('defineAdapter({});', {name: '13800000000'});
    assert.equal(badPhone.status, 1);
    assert.match(badPhone.stderr, /samples:personal-number/);
    assert.doesNotMatch(badPhone.stderr, /13800000000/);
    const good = scan('defineAdapter({});', {name: '示例2026秋'});
    assert.equal(good.status, 0, good.stderr);
  } finally {
    fs.rmSync(directory, {recursive: true});
  }
});

test('扫描拦截同名常量、跨作用域引用、解构或别名访问 sxd、表单与 HTML 身份泄漏及子路径越界', () => {
  const directory = fs.mkdtempSync(path.join(os.tmpdir(), 'edu-scan-strict-'));
  const writeManifest = (manifest) =>
    fs.writeFileSync(path.join(directory, 'manifest.json'), JSON.stringify(manifest));
  const scan = (script, samples = {}) => {
    fs.writeFileSync(path.join(directory, 'index.js'), script);
    fs.writeFileSync(path.join(directory, 'samples/suite.json'), JSON.stringify(samples, null, 2));
    return spawnSync(process.execPath, [new URL('./edu_scan.mjs', import.meta.url).pathname, directory], {encoding: 'utf8'});
  };
  try {
    fs.mkdirSync(path.join(directory, 'samples'));
    writeManifest({
      schools: [{id: 'sub', name: '合成学院', aliases: [], origin: 'https://jw.example.edu/jwweb', options: {}}],
      addressExample: 'https://jw.example.edu/jwweb',
      network: [
        {origin: '$school', pathPrefix: '/api/', methods: ['GET'], purposes: ['query']},
        {origin: '$school', pathPrefix: '/auth', methods: ['POST'], purposes: ['auth']},
        {origin: 'https://cas.example.edu', pathPrefix: '/sso/login', methods: ['GET'], purposes: ['auth']},
      ],
    });

    // 1. 常量按词法作用域解析，let 不算常量，同名常量直接拒绝。
    for (const badConst of [
      "const target = '/api/a'; { const target = '/api/b'; }\ndefineAdapter({});",
      "sxd.http.request({url: sxd.school.origin + inner, method: 'GET', purpose: 'query'});\n{ const inner = '/api/x'; }\ndefineAdapter({});",
      "let mutable = '/api/x';\nsxd.http.request({url: sxd.school.origin + mutable, method: 'GET', purpose: 'query'});\ndefineAdapter({});",
    ]) {
      const res = scan(badConst);
      assert.equal(res.status, 1, badConst);
    }

    // 2. sxd 成员禁止解构、别名或下标访问。
    for (const badSxd of [
      "const {request} = sxd.http;\ndefineAdapter({});",
      "const {http} = sxd;\ndefineAdapter({});",
      "const h = sxd.http;\ndefineAdapter({});",
      "const s = sxd.session;\ndefineAdapter({});",
      "sxd['http'].request({url: sxd.school.origin + '/api/x', method: 'GET', purpose: 'query'});\ndefineAdapter({});",
      "sxd.http['request']({url: sxd.school.origin + '/api/x', method: 'GET', purpose: 'query'});\ndefineAdapter({});",
    ]) {
      const res = scan(badSxd);
      assert.equal(res.status, 1, badSxd);
    }

    // 3. 子路径基础路径与段边界规则。
    assert.equal(
      scan(
        "const p = '/api/x';\nsxd.http.request({url: sxd.school.origin + p, method: 'GET', purpose: 'query'});\n" +
        "const q = encodeURIComponent('2026-1');\n" +
        "sxd.http.request({url: sxd.school.origin + '/api/list?term=' + q + '&page=1', method: 'GET', purpose: 'query'});\n" +
        "sxd.http.request({url: '/api/captcha?t=' + Date.now(), method: 'GET', purpose: 'query'});\n" +
        "sxd.http.request({url: '/auth', method: 'POST', purpose: 'auth'});\n" +
        "sxd.http.request({url: '/auth/token', method: 'POST', purpose: 'auth'});\n" +
        "sxd.http.request({url: 'https://cas.example.edu/sso/login', method: 'GET', purpose: 'auth'});\n" +
        "sxd.http.request({url: 'https://cas.example.edu/sso/login?service=' + q, method: 'GET', purpose: 'auth'});\ndefineAdapter({});",
      ).status,
      0,
    );
    for (const badPath of [
      "sxd.http.request({url: 'https://jw.example.edu/api/x', method: 'GET', purpose: 'query'});\ndefineAdapter({});",
      "sxd.http.request({url: '/authorize', method: 'POST', purpose: 'auth'});\ndefineAdapter({});",
      "sxd.http.request({url: 'https://cas.example.edu/sso/login2', method: 'GET', purpose: 'auth'});\ndefineAdapter({});",
      "let dyn = 'x';\nsxd.http.request({url: sxd.school.origin + '/api/' + dyn, method: 'GET', purpose: 'query'});\ndefineAdapter({});",
      "let dyn = 'x';\nsxd.http.request({url: sxd.school.origin + '/api/' + dyn + '?a=1', method: 'GET', purpose: 'query'});\ndefineAdapter({});",
      "let dyn = 'x';\nsxd.http.request({url: sxd.school.origin + '?a=' + dyn, method: 'GET', purpose: 'query'});\ndefineAdapter({});",
    ]) {
      assert.equal(scan(badPath).status, 1, badPath);
    }

    // 4. 样本中的表单正文与 HTML 正文都扫身份字段与号码形状，且不回显原值。
    const badForm = scan('defineAdapter({});', {
      scenarios: [{requests: [{body: 'user=realaccount&password=realpassword'}]}],
    });
    assert.equal(badForm.status, 1);
    assert.match(badForm.stderr, /samples:synthetic-identity/);
    assert.doesNotMatch(badForm.stderr, /realaccount|realpassword/);

    const badHtmlNumber = scan('defineAdapter({});', {
      scenarios: [{requests: [{response: {body: '<table><tr><td>2024010203</td></tr></table>'}}]}],
    });
    assert.equal(badHtmlNumber.status, 1);
    assert.match(badHtmlNumber.stderr, /samples:personal-number/);
    assert.doesNotMatch(badHtmlNumber.stderr, /2024010203/);

    const badHtmlName = scan('defineAdapter({});', {
      scenarios: [{requests: [{response: {body: '<p>姓名：某甲同学</p>'}}]}],
    });
    assert.equal(badHtmlName.status, 1);
    assert.match(badHtmlName.stderr, /samples:synthetic-identity/);
    assert.doesNotMatch(badHtmlName.stderr, /某甲同学/);

    const badPlainPassword = scan('defineAdapter({});', {
      scenarios: [{requests: [{body: 'user=synthetic&password=realpassword123'}]}],
    });
    assert.equal(badPlainPassword.status, 1);
    assert.match(badPlainPassword.stderr, /samples:synthetic-identity/);
    assert.doesNotMatch(badPlainPassword.stderr, /realpassword123/);

    const goodFormAndHtml = scan('defineAdapter({});', {
      scenarios: [{requests: [{
        body: 'user=synthetic&password=FA4B3999530B7D81D210530222D74D14&btn=%B5%BC%B3%F6',
        response: {body: '<p>姓名：合成学生 学号：synthetic-01</p>'},
      }]}],
    });
    assert.equal(goodFormAndHtml.status, 0, goodFormAndHtml.stderr);
  } finally {
    fs.rmSync(directory, {recursive: true});
  }
});
