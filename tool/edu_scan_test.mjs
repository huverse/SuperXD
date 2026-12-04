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
