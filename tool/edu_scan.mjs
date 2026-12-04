// node tool/edu_scan.mjs <插件目录>。复用 server 已锁定的 TypeScript 解析器。
// 扫描是投稿门槛，不能替代维护者审核和运行时网络边界。规则见适配仓库 docs/review.md。
import fs from 'node:fs';
import path from 'node:path';
import ts from '../server/node_modules/typescript/lib/typescript.js';

const directory = process.argv[2];
const fail = (reason) => { throw new Error(reason); };
const manifest = JSON.parse(fs.readFileSync(path.join(directory, 'manifest.json'), 'utf8'));
const source = ts.createSourceFile('index.js', fs.readFileSync(path.join(directory, 'index.js'), 'utf8'), ts.ScriptTarget.Latest, true, ts.ScriptKind.JS);
const constants = new Map();
const walk = (node, action) => { action(node); ts.forEachChild(node, child => walk(child, action)); };
walk(source, node => {
  if (ts.isVariableDeclaration(node) && ts.isIdentifier(node.name) && node.initializer) constants.set(node.name.text, node.initializer);
});
const staticText = (node, seen = new Set()) => {
  if (ts.isStringLiteralLike(node)) return node.text;
  if (node.getText(source) === 'sxd.school.origin') return '$school';
  if (ts.isIdentifier(node) && constants.has(node.text) && !seen.has(node.text)) return staticText(constants.get(node.text), new Set([...seen,node.text]));
  if (ts.isBinaryExpression(node) && node.operatorToken.kind === ts.SyntaxKind.PlusToken) {
    const left = staticText(node.left,seen),right = staticText(node.right,seen);
    return left === null || right === null ? null : left + right;
  }
  return null;
};
const schools = [...manifest.schools.map(s=>s.origin), manifest.addressExample];
const allowed = (text,method=null,purpose=null) => schools.every(school => {
  let url;
  try { url = new URL(text.startsWith('/') ? school+text : text.replace('$school',school)); } catch { return false; }
  return manifest.network.some(rule => {
    const origin = new URL(rule.origin === '$school' ? school : rule.origin);
    return origin.origin === url.origin && (origin.pathname === '/' || url.pathname === origin.pathname || url.pathname.startsWith(origin.pathname+'/')) &&
      url.pathname.startsWith(rule.pathPrefix) && (method === null || rule.methods.includes(method)) && (purpose === null || rule.purposes.includes(purpose));
  });
});
try {
  if (source.parseDiagnostics.length) fail('syntax');
  walk(source, node => {
    if (node.kind === ts.SyntaxKind.ImportKeyword || ts.isImportDeclaration(node)) fail('dangerous:import');
    if (ts.isIdentifier(node) && ['eval','Function','WebAssembly','fetch','XMLHttpRequest','require'].includes(node.text)) fail('dangerous:'+node.text);
    if (ts.isElementAccessExpression(node)) {
      const name = node.argumentExpression && staticText(node.argumentExpression);
      if (['constructor','eval','Function','WebAssembly','require','fetch'].includes(name)) fail('dangerous:computed');
    }
    if (ts.isPropertyAccessExpression(node) && node.name.text === 'constructor') fail('dangerous:constructor');
    if (ts.isArrayLiteralExpression(node) && node.elements.length > 256 && node.elements.every(ts.isNumericLiteral)) fail('obfuscated:numeric-array');
    if (ts.isPropertyAccessExpression(node) && node.getText(source)==='sxd.http.request' &&
        !(ts.isCallExpression(node.parent) && node.parent.expression===node)) fail('network:request-alias');
    if (ts.isStringLiteralLike(node)) {
      if (/[A-Za-z0-9+/=_-]{512}/.test(node.text) || /(?:\\x[0-9a-f]{2}|\\u[0-9a-f]{4}){16}/i.test(node.getText(source))) fail('obfuscated:encoded');
      if (/^https?:\/\//.test(node.text) && !allowed(node.text)) fail('network:literal');
      if (/^\/(?!\/)/.test(node.text) && !allowed(node.text)) fail('network:path');
    }
    if (ts.isCallExpression(node) && node.expression.getText(source)==='sxd.http.request') {
      const options=node.arguments[0];
      if (!options || !ts.isObjectLiteralExpression(options)) fail('network:dynamic-options');
      const fields = new Map(options.properties.filter(ts.isPropertyAssignment).map(p=>[p.name.getText(source).replaceAll(/['"]/g,''),p.initializer]));
      const url=fields.has('url')?staticText(fields.get('url')):null;
      const method=fields.has('method')?staticText(fields.get('method')):null;
      const purpose=fields.has('purpose')?staticText(fields.get('purpose')):null;
      if (url===null || method===null || purpose===null || !allowed(url,method,purpose)) fail('network:request');
    }
  });
  const scanSample = (value, key='') => {
    if (typeof value === 'string') {
      if (/(?<!\d)1[3-9]\d{9}(?!\d)|(?<!\d)\d{17}[\dXx](?!\d)/.test(value)) fail('samples:personal-number');
      if (/^(name|teacher|className|loginId|account|password)$/.test(key) &&
          value && !/synthetic|example|合成|示例|同学[甲乙]|教师[甲乙]/i.test(value)) fail('samples:synthetic-identity');
      if (value.startsWith('{') || value.startsWith('[')) {
        let nested; try { nested=JSON.parse(value); } catch { return; }
        scanSample(nested);
      }
    } else if (Array.isArray(value)) value.forEach(item=>scanSample(item,key));
    else if (value && typeof value === 'object') Object.entries(value).forEach(([name,item])=>{
      if (name==='bodyBase64') {
        scanSample(Buffer.from(item,'base64').toString('utf8'),'body');
      } else scanSample(item,name);
    });
  };
  scanSample(JSON.parse(fs.readFileSync(path.join(directory,'samples/suite.json'),'utf8')));
  process.stdout.write('[EduScan] result=ok\n');
} catch (error) { process.stderr.write(error.message+'\n');process.exitCode=1; }
