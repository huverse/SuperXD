// node tool/edu_scan.mjs <插件目录>。复用 server 已锁定的 TypeScript 解析器。
// 扫描是投稿门槛，不能替代维护者审核和运行时网络边界。规则见适配仓库 docs/review.md。
import fs from 'node:fs';
import path from 'node:path';
import ts from '../server/node_modules/typescript/lib/typescript.js';

const directory = process.argv[2];
let activeNode;
const location = (sourceFile, node) => {
  const position = sourceFile.getLineAndCharacterOfPosition(node.getStart(sourceFile));
  return sourceFile.fileName + ':' + (position.line + 1) + ':' + (position.character + 1);
};
const fail = (reason) => {
  const hint = reason.startsWith('network:') ? ' 请在请求处写可静态解析的 url、method、purpose，并核对 network' : '';
  throw new Error(location(source, activeNode ?? source) + ' ' + reason + hint);
};
const manifest = JSON.parse(fs.readFileSync(path.join(directory, 'manifest.json'), 'utf8'));
const source = ts.createSourceFile('index.js', fs.readFileSync(path.join(directory, 'index.js'), 'utf8'), ts.ScriptTarget.Latest, true, ts.ScriptKind.JS);

const walk = (node, action) => { action(node); ts.forEachChild(node, child => walk(child, action)); };
const isScopeNode = (node) =>
  ts.isSourceFile(node) || ts.isBlock(node) || ts.isFunctionLike(node) ||
  ts.isForStatement(node) || ts.isForInStatement(node) || ts.isForOfStatement(node) ||
  ts.isCatchClause(node) || ts.isCaseBlock(node);
const enclosingScope = (node) => {
  let cur = node.parent;
  while (cur && !isScopeNode(cur)) cur = cur.parent;
  return cur ?? source;
};
const functionScope = (node) => {
  let cur = node.parent;
  while (cur && !ts.isSourceFile(cur) && !ts.isFunctionLike(cur)) cur = cur.parent;
  return cur ?? source;
};
const collectBoundIdentifiers = (nameNode, out = []) => {
  if (!nameNode) return out;
  if (ts.isIdentifier(nameNode)) out.push(nameNode);
  else if (ts.isObjectBindingPattern(nameNode) || ts.isArrayBindingPattern(nameNode)) {
    for (const el of nameNode.elements) {
      if (ts.isBindingElement(el)) collectBoundIdentifiers(el.name, out);
    }
  }
  return out;
};

const scopeBindings = new Map();
const addBinding = (scope, name, info) => {
  if (!scopeBindings.has(scope)) scopeBindings.set(scope, new Map());
  scopeBindings.get(scope).set(name, info);
};

const seenConstNames = new Map();
const duplicateConstNodes = [];
walk(source, node => {
  if (ts.isVariableDeclaration(node)) {
    const isConst = ts.isVariableDeclarationList(node.parent) && (node.parent.flags & ts.NodeFlags.Const) !== 0;
    const isVar = ts.isVariableDeclarationList(node.parent) && (node.parent.flags & ts.NodeFlags.Let) === 0 && !isConst;
    const targetScope = isVar ? functionScope(node) : enclosingScope(node);
    const ids = collectBoundIdentifiers(node.name);
    for (const id of ids) {
      if (isConst) {
        if (seenConstNames.has(id.text)) duplicateConstNodes.push(id);
        else seenConstNames.set(id.text, id);
      }
      addBinding(targetScope, id.text, {
        kind: isConst && ts.isIdentifier(node.name) && node.initializer ? 'const' : 'other',
        decl: node,
        initializer: node.initializer ?? null,
      });
    }
  } else if ((ts.isFunctionDeclaration(node) || ts.isClassDeclaration(node)) && node.name) {
    addBinding(enclosingScope(node), node.name.text, { kind: 'other', decl: node, initializer: null });
    if (seenConstNames.has(node.name.text)) duplicateConstNodes.push(node.name);
  } else if (ts.isParameter(node)) {
    for (const id of collectBoundIdentifiers(node.name)) {
      addBinding(enclosingScope(node), id.text, { kind: 'other', decl: node, initializer: null });
    }
  } else if (ts.isCatchClause(node) && node.variableDeclaration) {
    for (const id of collectBoundIdentifiers(node.variableDeclaration.name)) {
      addBinding(node, id.text, { kind: 'other', decl: node.variableDeclaration, initializer: null });
    }
  }
});

const resolveConst = (idNode) => {
  let cur = idNode.parent;
  while (cur) {
    if (isScopeNode(cur) && scopeBindings.has(cur)) {
      const entry = scopeBindings.get(cur).get(idNode.text);
      if (entry) {
        if (entry.kind !== 'const' || !entry.initializer) return null;
        if (idNode.getStart(source) < entry.decl.getEnd()) return null;
        return entry.initializer;
      }
    }
    cur = cur.parent;
  }
  return null;
};

const staticText = (node, seen = new Set()) => {
  if (ts.isStringLiteralLike(node)) return node.text;
  if (node.getText(source) === 'sxd.school.origin') return '$school';
  if (ts.isIdentifier(node) && !seen.has(node.text)) {
    const init = resolveConst(node);
    return init ? staticText(init, new Set([...seen, node.text])) : null;
  }
  if (ts.isBinaryExpression(node) && node.operatorToken.kind === ts.SyntaxKind.PlusToken) {
    const left = staticText(node.left, seen), right = staticText(node.right, seen);
    return left === null || right === null ? null : left + right;
  }
  return null;
};
const hasQueryStarted = (text) => /^(?:\/(?!\/)|\$school\/|https?:\/\/[^/?#]+\/)[^?#]*\?/.test(text);
const staticUrl = (node, seen = new Set()) => {
  const exact = staticText(node, seen);
  if (exact !== null) return exact;
  if (ts.isIdentifier(node) && !seen.has(node.text)) {
    const init = resolveConst(node);
    return init ? staticUrl(init, new Set([...seen, node.text])) : null;
  }
  if (ts.isBinaryExpression(node) && node.operatorToken.kind === ts.SyntaxKind.PlusToken) {
    const left = staticUrl(node.left, seen);
    if (left !== null && hasQueryStarted(left)) return left;
  }
  return null;
};

// [人工决策-2026-12-04 19:57:41] 路径前缀相对 $school 基础路径，并按路径段匹配。
const matchesPrefix = (pathname, prefix) =>
  prefix.endsWith('/') ? pathname.startsWith(prefix) : pathname === prefix || pathname.startsWith(prefix + '/');
const relativeSchoolPath = (schoolUrl, targetUrl) => {
  if (targetUrl.origin !== schoolUrl.origin) return null;
  const full = targetUrl.pathname || '/';
  const base = schoolUrl.pathname === '/' ? '' : schoolUrl.pathname.replace(/\/$/, '');
  if (!base) return full;
  if (full === base) return '/';
  return full.startsWith(base + '/') ? full.slice(base.length) : null;
};

const schools = [...manifest.schools.map(s => s.origin), manifest.addressExample];
const allowed = (text, method = null, purpose = null) => schools.every(school => {
  let url, schoolUrl;
  try {
    schoolUrl = new URL(school);
    url = new URL(text.startsWith('/') ? school + text : text.replace('$school', school));
  } catch { return false; }
  const fullPath = url.pathname || '/';
  return manifest.network.some(rule => {
    if ((method !== null && !rule.methods.includes(method)) || (purpose !== null && !rule.purposes.includes(purpose))) {
      return false;
    }
    if (rule.origin === '$school') {
      const rel = relativeSchoolPath(schoolUrl, url);
      return rel !== null && matchesPrefix(rel, rule.pathPrefix);
    }
    const fixed = new URL(rule.origin);
    const fixedBase = fixed.pathname === '/' ? '' : fixed.pathname.replace(/\/$/, '');
    return fixed.origin === url.origin &&
      (!fixedBase || fullPath === fixedBase || fullPath.startsWith(fixedBase + '/')) &&
      matchesPrefix(fullPath, rule.pathPrefix);
  });
});

const gbkDecoder = new TextDecoder('gbk', { fatal: false });
const utf8FatalDecoder = new TextDecoder('utf-8', { fatal: true });
const decodeBytesText = (buf) => {
  try { return utf8FatalDecoder.decode(buf); } catch { return gbkDecoder.decode(buf); }
};
const decodePercent = (raw) => {
  const spaced = raw.replace(/\+/g, ' ');
  try { return decodeURIComponent(spaced); } catch {
    const bytes = [];
    for (let i = 0; i < spaced.length; i++) {
      if (spaced[i] === '%' && /^[0-9a-fA-F]{2}$/.test(spaced.slice(i + 1, i + 3))) {
        bytes.push(parseInt(spaced.slice(i + 1, i + 3), 16));
        i += 2;
      } else {
        bytes.push(...Buffer.from(spaced[i], 'utf8'));
      }
    }
    return decodeBytesText(Uint8Array.from(bytes));
  }
};
const decodeHtmlEntities = (text) =>
  text
    .replace(/&#(\d+);/g, (_, code) => String.fromCodePoint(Math.min(Number(code), 0x10ffff)))
    .replace(/&#x([0-9a-fA-F]+);/g, (_, hex) => String.fromCodePoint(Math.min(parseInt(hex, 16), 0x10ffff)))
    .replace(/&nbsp;/gi, ' ');
const isSyntheticValue = (value) => /synthetic|example|合成|示例|同学[甲乙]|教师[甲乙]/i.test(value);
const isEncryptedPasswordValue = (value) =>
  /^[0-9a-fA-F]{32,}$/.test(value) || /^[A-Za-z0-9+/]{64,}={0,2}$/.test(value);
const identityKeyPattern = /^(name|teacher|className|loginId|account|password|user|username|student|studentId)$/i;
const numberShapePattern = /(?<!\d)1[3-9]\d{9}(?!\d)|(?<!\d)\d{17}[\dXx](?!\d)/;
const htmlStudentNumberPattern = /(?<!\d)\d{8,12}(?!\d)/;

try {
  if (source.parseDiagnostics.length) fail('syntax');
  if (duplicateConstNodes.length) {
    activeNode = duplicateConstNodes[0];
    fail('obfuscated:duplicate-const');
  }
  walk(source, node => {
    activeNode = node;
    if (node.kind === ts.SyntaxKind.ImportKeyword || ts.isImportDeclaration(node)) fail('dangerous:import');
    if (ts.isIdentifier(node) && ['eval', 'Function', 'WebAssembly', 'fetch', 'XMLHttpRequest', 'require'].includes(node.text)) {
      fail('dangerous:' + node.text);
    }
    if (ts.isElementAccessExpression(node)) {
      const name = node.argumentExpression && staticText(node.argumentExpression);
      if (['constructor', 'eval', 'Function', 'WebAssembly', 'require', 'fetch'].includes(name)) fail('dangerous:computed');
    }
    if (ts.isPropertyAccessExpression(node) && node.name.text === 'constructor') fail('dangerous:constructor');
    if (ts.isArrayLiteralExpression(node) && node.elements.length > 256 && node.elements.every(ts.isNumericLiteral)) {
      fail('obfuscated:numeric-array');
    }
    if (
      ts.isIdentifier(node) &&
      node.text === 'sxd' &&
      !(ts.isPropertyAccessExpression(node.parent) && node.parent.name === node) &&
      !((ts.isPropertyAssignment(node.parent) || ts.isMethodDeclaration(node.parent)) && node.parent.name === node)
    ) {
      if (scopeBindings.get(enclosingScope(node))?.has('sxd')) fail('network:sxd-shadow');
      if (!ts.isPropertyAccessExpression(node.parent) || node.parent.expression !== node) fail('network:sxd-alias');
      const p1 = node.parent;
      const m1 = p1.name.text;
      if (m1 === 'fail' || m1 === 'log') {
        if (!ts.isCallExpression(p1.parent) || p1.parent.expression !== p1) fail('network:sxd-alias');
      } else if (m1 === 'school') {
        if (!ts.isPropertyAccessExpression(p1.parent) || p1.parent.expression !== p1) fail('network:sxd-alias');
      } else if (['http', 'html', 'encoding', 'crypto', 'session', 'cookies'].includes(m1)) {
        if (!ts.isPropertyAccessExpression(p1.parent) || p1.parent.expression !== p1) fail('network:sxd-alias');
        const p2 = p1.parent;
        if (!ts.isCallExpression(p2.parent) || p2.parent.expression !== p2) fail('network:request-alias');
      } else {
        fail('network:sxd-alias');
      }
    }
    if (ts.isStringLiteralLike(node)) {
      if (/[A-Za-z0-9+/=_-]{512}/.test(node.text) || /(?:\\x[0-9a-f]{2}|\\u[0-9a-f]{4}){16}/i.test(node.getText(source))) {
        fail('obfuscated:encoded');
      }
      if (/^https?:\/\//.test(node.text) && !allowed(node.text)) fail('network:literal');
      if (/^\/(?!\/)/.test(node.text) && !allowed(node.text)) fail('network:path');
    }
    if (ts.isCallExpression(node) && node.expression.getText(source) === 'sxd.http.request') {
      const options = node.arguments[0];
      if (!options || !ts.isObjectLiteralExpression(options)) fail('network:dynamic-options');
      const fields = new Map(options.properties.filter(ts.isPropertyAssignment).map(p => [p.name.getText(source).replaceAll(/['"]/g, ''), p.initializer]));
      const url = fields.has('url') ? staticUrl(fields.get('url')) : null;
      const method = fields.has('method') ? staticText(fields.get('method')) : null;
      const purpose = fields.has('purpose') ? staticText(fields.get('purpose')) : null;
      if (url === null || method === null || purpose === null || !allowed(url, method, purpose)) fail('network:request');
    }
  });

  const sampleText = fs.readFileSync(path.join(directory, 'samples/suite.json'), 'utf8');
  const sampleSource = ts.parseJsonText('samples/suite.json', sampleText);
  const scanSample = (node, sourceFile, field, key = '', anchor = null) => {
    const at = anchor ?? location(sourceFile, node);
    const reject = (subField, reason, hint) => { throw new Error(at + ' ' + subField + ' ' + reason + ' ' + hint); };
    if (ts.isStringLiteralLike(node)) {
      const value = key === 'bodyBase64' ? decodeBytesText(Buffer.from(node.text, 'base64')) : node.text;
      if (numberShapePattern.test(value)) {
        reject(field, 'samples:personal-number', '检测到号码形状，请替换为合成标识（值已隐藏）');
      }
      if (/^(name|teacher|className|loginId|account|password)$/.test(key) && value && !isSyntheticValue(value)) {
        reject(field, 'samples:synthetic-identity', '该字段需包含 synthetic、example、合成或示例等标记（值已隐藏）');
      }
      const trimmed = value.trim();
      if (trimmed.startsWith('{') || trimmed.startsWith('[')) {
        const nested = ts.parseJsonText('embedded.json', trimmed);
        if (!nested.parseDiagnostics.length && nested.statements.length) {
          scanSample(nested.statements[0].expression, nested, field + (key === 'bodyBase64' ? '<base64>' : '<json>'), '', at);
        }
      } else if (/<[A-Za-z!/]/.test(value) || /&#x?[0-9a-fA-F]+;/.test(value)) {
        const cleaned = value.replace(/<script\b[\s\S]*?<\/script>|<style\b[\s\S]*?<\/style>/gi, ' ');
        const joinedText = decodeHtmlEntities(cleaned.replace(/<[^>]*>/g, ''));
        const spacedText = decodeHtmlEntities(cleaned.replace(/<[^>]*>/g, ' '));
        if (
          numberShapePattern.test(joinedText) ||
          numberShapePattern.test(spacedText) ||
          htmlStudentNumberPattern.test(spacedText)
        ) {
          reject(field + '<html>', 'samples:personal-number', '检测到号码形状，请替换为合成标识（值已隐藏）');
        }
        const labelRe = /(?:姓名|学号|教师|授课教师|任课教师|班级|行政班级|所在班级)\s*[：:]\s*([^\s<,，;；|]+)/g;
        let match;
        while ((match = labelRe.exec(spacedText)) !== null) {
          if (match[1] && !isSyntheticValue(match[1])) {
            reject(field + '<html>', 'samples:synthetic-identity', '该字段需包含 synthetic、example、合成或示例等标记（值已隐藏）');
          }
        }
      } else if (
        (key === 'body' || key === 'bodyBase64' || trimmed.includes('&')) &&
        /^[A-Za-z0-9_.%\[\]-]+=[^&\s]*(&[A-Za-z0-9_.%\[\]-]+=[^&\s]*)*$/.test(trimmed)
      ) {
        for (const part of trimmed.split('&')) {
          const eq = part.indexOf('=');
          if (eq <= 0) continue;
          const formKey = decodePercent(part.slice(0, eq));
          const formVal = decodePercent(part.slice(eq + 1));
          if (numberShapePattern.test(formVal)) {
            reject(field + '<form>.' + formKey, 'samples:personal-number', '检测到号码形状，请替换为合成标识（值已隐藏）');
          }
          if (
            identityKeyPattern.test(formKey) &&
            formVal &&
            !isSyntheticValue(formVal) &&
            !(/^password$/i.test(formKey) && isEncryptedPasswordValue(formVal))
          ) {
            reject(field + '<form>.' + formKey, 'samples:synthetic-identity', '该字段需包含 synthetic、example、合成或示例等标记（值已隐藏）');
          }
        }
      }
    } else if (ts.isArrayLiteralExpression(node)) {
      node.elements.forEach((child, index) => scanSample(child, sourceFile, field + '[' + index + ']', key, anchor));
    } else if (ts.isObjectLiteralExpression(node)) {
      node.properties.forEach(property => {
        const name = property.name.text;
        scanSample(property.initializer, sourceFile, field + '.' + name, name, anchor);
      });
    }
  };
  if (sampleSource.parseDiagnostics.length || !sampleSource.statements.length) {
    throw new Error('samples/suite.json syntax:json 格式无效');
  }
  scanSample(sampleSource.statements[0].expression, sampleSource, '$');
  process.stdout.write('[EduScan] result=ok\n');
} catch (error) { process.stderr.write(error.message + '\n'); process.exitCode = 1; }
