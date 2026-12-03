// 宿主内部引导，不是插件 API；所有 Dart 桥引用留在闭包内。
const scriptBootstrap = r'''
(() => {
  const syncBridge = globalThis.__sync;
  const httpBridge = globalThis.__http;
  const logBridge = globalThis.__log;
  const cookieBridge = globalThis.__cookie;
  const parse = JSON.parse, stringify = JSON.stringify;
  const freeze = Object.freeze;
  const arrayIsArray=Array.isArray, finite=Number.isFinite, getPrototype=Object.getPrototypeOf;
  const objectPrototype=Object.prototype;
  const ownKeys=Reflect.ownKeys, descriptor=Object.getOwnPropertyDescriptor;
  const weakHas=Function.prototype.call.bind(WeakSet.prototype.has), weakAdd=Function.prototype.call.bind(WeakSet.prototype.add), weakDelete=Function.prototype.call.bind(WeakSet.prototype.delete);
  const inspect=(item,seen,depth)=>{
    if(depth>128)throw new Error('depth');
    if(item===null||typeof item==='string'||typeof item==='boolean'||typeof item==='number'&&finite(item))return;
    if(typeof item!=='object'||(!arrayIsArray(item)&&getPrototype(item)!==objectPrototype&&getPrototype(item)!==null)||weakHas(seen,item))throw new Error('output');
    weakAdd(seen,item);
    for(const key of ownKeys(item)){
      if(arrayIsArray(item)&&key==='length')continue;
      const entry=descriptor(item,key);
      if(typeof key!=='string'||entry.get||entry.set||!entry.enumerable)throw new Error('output');
      inspect(entry.value,seen,depth+1);
    }
    weakDelete(seen,item);
  };
  const WeakSetType=WeakSet;
  const arrayMap=Function.prototype.call.bind(Array.prototype.map), arraySome=Function.prototype.call.bind(Array.prototype.some), arrayIncludes=Function.prototype.call.bind(Array.prototype.includes);
  const hasOwn=Function.prototype.call.bind(Object.prototype.hasOwnProperty);
  const failures = new WeakSetType();
  const failAdd=Function.prototype.call.bind(WeakSet.prototype.add);
  const failHas=Function.prototype.call.bind(WeakSet.prototype.has);
  const school = parse(globalThis.__school);
  const capabilities = parse(globalThis.__capabilities);
  const methods = {password:'login',captcha:'refreshCaptcha',profile:'profile',terms:'terms',schedule:'schedule',grades:'grades',bells:'bells'};
  const invokeSync = (method,args) => parse(syncBridge(method,stringify(args)));
  const node = (value) => value === null ? null : freeze({
    select: (css) => invokeSync('html.select',[value.id,css]).map(node),
    selectOne: (css) => node(invokeSync('html.selectOne',[value.id,css])),
    text: () => value.text,
    attr: (name) => hasOwn(value.attributes,name) ? value.attributes[name] : null,
    get tag() { return value.tag; },
    children: () => invokeSync('html.children',[value.id]).map(node),
  });
  const synchronous = (prefix,names) => freeze(Object.fromEntries(names.map((name)=>[name,(...args)=>invokeSync(prefix+'.'+name,args)])));
  freeze(school.options);freeze(school);
  Object.defineProperty(globalThis,'sxd',{value:freeze({
    school,
    http:freeze({request:async(options)=>parse(await httpBridge(stringify(options)))}),
    html:freeze({parse:(text)=>node(invokeSync('html.parse',[text]))}),
    encoding:synchronous('encoding',['encode','decode','toHex','fromHex','urlEncode']),
    crypto:synchronous('crypto',['md5','sha1','sha256','hmacSha256','cipher','rsaEncrypt']),
    session:synchronous('session',['get','set','delete','clear']),
    cookies:freeze({get:(name)=>parse(cookieBridge(name))}),
    log:(level,message)=>logBridge(level,message),
    fail:(code,message)=>{const error=freeze({code,message});failAdd(failures,error);return error;},
  }),writable:false,configurable:false});
  let adapter,definitions=0;
  Object.defineProperty(globalThis,'defineAdapter',{value:(value)=>{definitions++;adapter=value;},writable:false,configurable:false});
  const check = () => {
    if(definitions!==1 || adapter===null || typeof adapter!=='object')throw new Error('definition');
    const expected=arrayMap(capabilities,(name)=>methods[name]);
    const own=ownKeys(adapter);
    if(own.length!==expected.length || arraySome(own,(name)=>!arrayIncludes(expected,name)) || arraySome(expected,(name)=>typeof adapter[name]!=='function'))throw new Error('capabilities');
  };
  const run = async(method,input) => {
    try {
      check();
      if(method==='check')return stringify({ok:true,value:null});
      const value=await adapter[method](parse(input));
      try {
        inspect(value,new WeakSetType(),0);
        return stringify({ok:true,value},(key,item)=>{
          if(item===null)return item;
          const type=typeof item;
          if(type==='string'||type==='boolean'||(type==='number'&&finite(item)))return item;
          if(type==='object'&&(arrayIsArray(item)||getPrototype(item)===objectPrototype||getPrototype(item)===null))return item;
          throw new Error('output');
        });
      } catch (_) { return stringify({ok:false,invalidResult:true}); }
    } catch(error) {
      if(error!==null && typeof error==='object' && failHas(failures,error))return stringify({ok:false,failure:error});
      return stringify({ok:false,scriptError:true});
    }
  };

  for(const name of ['__sync','__http','__log','__cookie','__school','__capabilities'])delete globalThis[name];
  for(const fn of [function(){},async function(){},function*(){},async function*(){}]) {
    Object.defineProperty(Object.getPrototypeOf(fn),'constructor',{value:undefined,writable:false,configurable:false});
  }
  Object.defineProperty(globalThis,'eval',{value:undefined,writable:false,configurable:false});
  Object.defineProperty(globalThis,'Function',{value:undefined,writable:false,configurable:false});
  return run;
})();
''';
