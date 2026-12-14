// GPL-3.0-or-later. 参考规则来自 lib/edu/kingo_client.dart 及其解析器。
(() => {
  const failure = (code,message) => { throw sxd.fail(code,message); };
  const format = () => failure('PAGE_CHANGED','教务页面结构无法识别');
  const parseJson = (text) => { try { return JSON.parse(text); } catch (_) { format(); } };
  const capture = (text,pattern) => pattern.exec(text)?.[1] ?? '';
  const state = sxd.session;
  const textOf = (node) => node?.text() ?? '';
  const splitCourse = (text) => {const match=/^\[([^\]]+)\](.*)$/.exec(text);return match ? [match[1],match[2].trim()] : ['',text];};
  const expired = (text) => {if(/凭证已失效|kingo\.guest|请重新登录|\/cas\/logon\.action|location(?:\.href)?\s*=\s*['"][^'"]*cas\/login/.test(text))failure('SESSION_EXPIRED','教务登录已失效，需要重新登录');};
  const request = async (method,url,body,referer,purpose='query',responseType='text') => {
    const headers={Accept:responseType==='base64'?'image/jpeg,image/*':'text/plain, */*; q=0.01'};
    if(referer)headers.Referer=referer.startsWith('http')?referer:sxd.school.origin+referer;
    if(body!==undefined)headers['Content-Type']='application/x-www-form-urlencoded; charset=UTF-8';
    const options={url,method,purpose,headers,responseType};if(body!==undefined)options.body=body;
    const response=await sxd.http.request(options);
    if(response.status>=300&&response.status<400){
      if(response.location?.includes('/frame/errors/406'))failure('RATE_LIMITED','教务提示请求太过频繁，请约1分钟后再同步');
      if(response.location?.includes('/cas/login'))failure('SESSION_EXPIRED','教务登录已失效，需要重新登录');
    }
    if(response.status<200||response.status>=300)failure('NOT_AVAILABLE','教务请求失败');
    return response;
  };
  const get=async(url,referer,purpose='query')=>(await request('GET',url,undefined,referer,purpose)).text;
  const post=async(url,body,referer,purpose='query')=>(await request('POST',url,body,referer,purpose)).text;
  const md5=(text)=>sxd.crypto.md5(sxd.encoding.fromHex([...text].map((character)=>(character.charCodeAt(0)&255).toString(16).padStart(2,'0')).join('')),{output:'hex'});
  const latinBase64=(text)=>sxd.encoding.fromHex(Array.from({length:text.length},(_,i)=>(text.charCodeAt(i)&255).toString(16).padStart(2,'0')).join(''));
  const utf16Block=(text)=>sxd.encoding.fromHex(Array.from({length:4},(_,i)=>(i<text.length?text.charCodeAt(i):0).toString(16).padStart(4,'0')).join(''));
  // 青果前端的 PC-1 排列与标准 DES 不同（kingo_des.dart _generateKeys）。
  // 重排输入密钥，让标准 DES 的 PC-1 产出同样的 56 位；分组算法仍走宿主。
  const desKey=(text)=>{
    const bytes=Array.from({length:8},(_,i)=>{const unit=text.charCodeAt(Math.floor(i/2))||0;return i%2?unit&255:unit>>>8;});
    const bits=bytes.flatMap((byte)=>Array.from({length:8},(_,i)=>(byte>>>(7-i))&1));
    const pc1=[57,49,41,33,25,17,9,1,58,50,42,34,26,18,10,2,59,51,43,35,27,19,11,3,60,52,44,36,63,55,47,39,31,23,15,7,62,54,46,38,30,22,14,6,61,53,45,37,29,21,13,5,28,20,12,4];
    const desired=Array.from({length:56},(_,i)=>bits[8*(7-i%8)+Math.floor(i/8)]),out=Array(64).fill(0);
    pc1.forEach((position,index)=>{out[position-1]=desired[index];});
    return sxd.encoding.fromHex(Array.from({length:8},(_,i)=>parseInt(out.slice(i*8,i*8+8).join(''),2).toString(16).padStart(2,'0')).join(''));
  };
  // 登录加密逐 4 个 UTF-16 单元，以密钥的每 4 单元串行 DES；见 kingo_des.dart。
  const encrypt=(plain,key)=>{
    let hex='';
    for(let offset=0;offset<plain.length;offset+=4){
      let data=utf16Block(plain.slice(offset,offset+4));
      for(let index=0;index<key.length;index+=4)data=sxd.crypto.cipher({algorithm:'des',mode:'ecb',padding:'none',key:desKey(key.slice(index,index+4)),data});
      hex+=sxd.encoding.toHex(data).toUpperCase();
    }
    return sxd.encoding.encode(hex,'utf-8');
  };
  const loginPlain=(account,password,session,captcha)=>{
    let bits=0;for(let i=0;i<password.length;i++){const value=password.charCodeAt(i);bits|=value>=48&&value<=57?8:value>=97&&value<=122?4:value>=65&&value<=90?2:1;}
    return `_u${captcha}=${latinBase64(account+';;'+session)}&_p${captcha}=${md5(md5(password)+md5(captcha.toLowerCase()))}&randnumber=${captcha}&isPasswordPolicy=${password.length<6||password===account?'0':'1'}&txt_mm_expression=${bits}&txt_mm_length=${password.length}&txt_mm_userzh=${password.toLowerCase().trim().includes(account.toLowerCase().trim())?'1':'0'}&hid_flag=${captcha?'':'1'}&hidlag=1&hid_dxyzm=`;
  };
  const profileOf=(text)=>{
    const userCode=capture(text,/G_USER_CODE\s*=\s*'([^']*)'/),year=capture(text,/_currentXn\s*=\s*'([^']*)'/),half=capture(text,/_currentXq\s*=\s*'([^']*)'/),loginId=capture(text,/_loginid\s*=\s*'([^']*)'/);
    if(!loginId||!userCode||userCode==='kingo.guest'||!year||!half)format();
    state.set('userCode',userCode);return {loginId,currentTermId:year+'-'+half};
  };
  const terms=async()=>{
    const shell=await get('/public/SchoolTimetable.jsp');state.set('timetableOpened','1');
    const text=await post('/frame/droplist/getDropLists.action','comboBoxName=MsXnxqDxDesc&paramValue=&isYXB=0&isCDDW=0&isXQ=0&isDJKSLB=0&isZY=0','/public/SchoolTimetable.jsp');expired(text);
    const rows=parseJson(text);if(!Array.isArray(rows))format();
    const listed=rows.map((row)=>{if(!row||typeof row!=='object'||!/^\d{4}-\d$/.test(row.code)||typeof row.name!=='string')format();return {id:row.code,name:row.name,year:row.code.split('-')[0]};});
    state.set('terms',JSON.stringify(listed));
    const year=capture(shell,/id="xn"[^>]*value="(\d{4})"/),half=capture(shell,/id="xq_m"[^>]*value="(\d)"/);
    const current=listed.find((term)=>term.id===year+'-'+half);return current?{terms:listed,currentTermId:current.id}:{terms:listed};
  };
  const captcha=async(hint='请输入图中的验证码')=>{
    const image=await request('GET','/cas/genValidateCode?v='+(Date.now()%100+1),undefined,undefined,'auth','base64');
    return {imageBase64:image.base64,contentType:(image.headers['content-type']??'image/jpeg').split(';')[0],prompt:'请输入图中的验证码',hint};
  };
  const login=async({account,password,captcha:code=''})=>{
    state.delete('gradeForm');state.delete('timetableOpened');let pageSession=state.get('pageSession');
    if(!state.get('loginPageLoaded')){const page=await get('/cas/login.action',undefined,'auth');pageSession=capture(page,/_ssessionid\s*=\s*"([^"]+)"/);if(pageSession)state.set('pageSession',pageSession);state.set('loginPageLoaded','1');}if(!pageSession)pageSession=sxd.cookies.get('JSESSIONID')??'';if(!pageSession)format();
    const random=Date.now();await get('/custom/js/GetKingoEncypt.jsp?random='+random,'/cas/login.action','auth');const script=await get('/custom/js/SetKingoEncypt.jsp?random='+random,'/cas/login.action','auth');
    const salt=script.includes('getEncParams_salt')?(await get('/frame/homepage?method=getTempSalt','/cas/login.action','auth')).trim():'';
    const key=(await get('/frame/homepage?method=getTempDeskey','/cas/login.action','auth')).trim(),timestamp=(await get('/frame/homepage?method=getTempNowtime','/cas/login.action','auth')).trim();if(!key||!timestamp)format();
    const plain=loginPlain(account,password,pageSession,code);
    const classic=md5(md5(plain)+md5(timestamp));
    const raw=await post('/cas/logon.action',`params=${encrypt(plain,key)}&token=${salt?md5(classic+md5(salt)):classic}&timestamp=${timestamp}&deskey=&ssessionid=${pageSession}`,'/cas/login.action','auth');
    const result=parseJson(raw);if(!result||typeof result!=='object'||Array.isArray(result))format();
    const status=String(result.status),message=String(result.message??''),text=message.split('|')[0],count=Number(message.split('|')[1]);
    if(status!=='200'){
      if(status==='401'||text.includes('验证码')||count>=2)return {status:'captcha',captcha:await captcha(status==='401'||text.includes('验证码')?'验证码不正确，请重新输入':text||'请输入图中的验证码')};
      if(text.includes('已输错')||text.includes('账号或密码'))failure('INVALID_CREDENTIALS',text||'账号或密码不正确');
      if(text.includes('锁定'))failure('ACCOUNT_LOCKED',text);
      if(/凭证已失效|请重新登录/.test(text))failure('SESSION_EXPIRED','教务登录已失效，需要重新登录');
      failure('NOT_AVAILABLE',text||'教务登录失败');
    }
    if(typeof result.result!=='string')format();const site=/^https?:\/\/[^/]+/.exec(sxd.school.origin)?.[0]??sxd.school.origin;let location=result.result;if(!location.startsWith('http'))location=location.startsWith('/')?site+location:sxd.school.origin+'/'+location;
    await get(location,'/cas/login.action','auth');const identity=profileOf(await get('/frame/home/js/SetMainInfo.jsp',location,'auth'));
    const listed=await terms();return {status:'ok',loginId:identity.loginId,terms:listed.terms,currentTermId:listed.currentTermId??identity.currentTermId};
  };
  const cleanHtml=(text)=>text.replace(/<script\b[\s\S]*?<\/script>|<style\b[\s\S]*?<\/style>/gi,'').replace(/<br\s*\/?\s*>/gi,' ').replace(/<\/t[dh]>/gi,' $&');
  const schedule=async({term})=>{
    const [year,half]=term.id.split('-');const page=await get('/wsxk/xkjg.ckdgxsxdkchj_data10319.jsp?params='+encodeURIComponent(sxd.encoding.encode(`xn=${year}&xq=${half}&xh=${state.get('userCode')??''}`,'utf-8')),'/student/xkjg.wdkb.jsp?menucode=S20301');expired(page);
    const markup=/<table\b/i.test(page)?page:page.replace(/<tbody/gi,'<table><tbody').replace(/<\/tbody>/gi,'</tbody></table>');
    const document=sxd.html.parse(cleanHtml(markup)),text=textOf(document);
    const countText=capture(text,/课程门数\s*[：:]\s*(\d+)/),count=countText===''?null:Number(countText);
    if(!text.includes('学生个人课表')&&!text.includes('上课时间地点')&&count===null)format();
    const emptyRow=/^(?:(?:暂无|没有|无)(?:选课|课程|课表)(?:数据|信息|记录)?|未查询到(?:相关|符合条件的)?(?:课程|课表|记录)|没有符合条件的记录|没有检索到记录)[！!。\s]*$/;
    const explicit=/(?:暂无|没有|无)(?:选课|课程|课表)(?:数据|信息|记录)?|未查询到(?:相关|符合条件的)?(?:课程|课表|记录)|没有符合条件的记录|没有检索到记录/.test(text);
    const courses=[],ids=new Set();
    for(const row of document.select('tr')){
      const elements=row.children().filter((cell)=>['td','th'].includes(cell.tag)),cells=elements.map(textOf);
      if(cells.some((cell)=>cell.includes('上课时间地点'))||elements.every((cell)=>cell.tag==='th'))continue;
      if(cells.length===1&&!emptyRow.test(cells[0])){if(/权限|失败|维护|异常|错误/.test(cells[0]))format();continue;}
      const candidate=cells.length>=12&&/^\[[^\]]+\]/.test(cells[2]);
      if(!candidate){if(cells.length===1&&emptyRow.test(cells[0]))continue;if(explicit&&cells.length>0&&cells.length<12)format();continue;}
      const [code,name]=splitCourse(cells[2]),teacher=splitCourse(cells[6])[1];let sectionId=cells[0];
      for(const cell of elements)if((cell.attr('id')??'').toLowerCase().endsWith('_skbjdm'))sectionId=textOf(cell);
      if(!code||!name||!sectionId||ids.has(code+'\0'+sectionId))format();ids.add(code+'\0'+sectionId);
      const meetings=cells[10].split('；').map((part)=>part.trim()).filter(Boolean).map((part)=>{
        const match=/^(.+?)周(?:\((单|双)\))?\s*([一二三四五六日])\[(\d+)(?:-(\d+))?\]\s*(.*)$/.exec(part);if(!match)format();
        const parity=match[2]==='单'?'odd':match[2]==='双'?'even':'all',weeks=[];
        for(const range of match[1].split(',')){const bounds=/^(\d+)(?:-(\d+))?$/.exec(range.trim());if(!bounds)format();const start=Number(bounds[1]),end=Number(bounds[2]??bounds[1]);if(start<1||end<start||end>60)format();for(let week=start;week<=end;week++){if(parity==='odd'&&week%2===0||parity==='even'&&week%2!==0)continue;weeks.push(week);}}
        return {weekday:'一二三四五六日'.indexOf(match[3])+1,periodStart:Number(match[4]),periodEnd:Number(match[5]??match[4]),place:match[6].trim().replace(/\(\d+\)\s*$/,'').trim(),weeks,parity};
      });
      courses.push({code,name,sectionId,credit:cells[4]===''?null:Number(cells[4]),teacher,meetings});
    }
    // 人工决策沿用 parse_schedule.dart：显式空与唯一课程代码计数，多教学班全部保留。
    if(count!==null&&count!==new Set(courses.map((course)=>course.code)).size)format();if(!courses.length&&count!==0&&!explicit)format();
    return {empty:courses.length===0,courses,termName:capture(text,/(\d{4}\s*-\s*\d{4}\s*学年.{0,12}?学期)/).replace(/\s+/g,''),student:{loginId:capture(text,/学号：\s*(\S+)/),name:capture(text,/姓名：\s*(\S+)/),className:capture(text,/所在班级：\s*(.+?)\s*(?:课程门数|$)/)}};
  };
  const gradeColumn=(text)=>({序号:'index',课程:'name',课程名称:'name','课程/环节':'name',课程代码:'code',课程编号:'code',学分:'credit',成绩:'score',有效成绩:'score',获得学分:'earnedCredit',已获学分:'earnedCredit',取得学分:'earnedCredit',绩点:'gradePoint',平时:'usualScore',平时成绩:'usualScore',期中:'midtermScore',期中成绩:'midtermScore',期末:'finalScore',期末成绩:'finalScore',技能:'skillScore',技能成绩:'skillScore',总评:'totalScore',总评成绩:'totalScore',综合成绩:'totalScore'}[text.replace(/\s+/g,'')]??(['课程性质','类别','考核方式','修读方式','修读性质','考试性质','取得方式'].includes(text)?text:''));
  const summaryColumn=(text)=>({获得学分:'earnedCredit',已获学分:'earnedCredit',取得学分:'earnedCredit',平均学分绩点:'gpa',平均绩点:'gpa',获得平均学分绩点:'gpa',平均分:'averageScore',平均成绩:'averageScore',加权平均分:'weightedAverage',加权平均成绩:'weightedAverage'}[text.replace(/\s+/g,'')]??'');
  const numeric=(text)=>text===''?null:/^-?\d+(?:\.\d+)?$/.test(text)?Number(text):text;
  const emptyGrades=(text)=>/(?:没有|暂无|无)成绩(?:记录|信息|数据)?|没有检索到记录|没有符合条件的记录|(?:记录数|课程门数)[：:]\s*0(?:\D|$)/.test(text);
  const gradePage=(page,original)=>{
    const document=sxd.html.parse(cleanHtml(page)),text=textOf(document);if(!text.includes('学生成绩')||/没有访问权限|无权访问|系统维护|查询失败|服务异常|请重新登录/.test(text))format();
    const courses=[],summaries=[];let found=false;
    for(const table of document.select('table').filter((table)=>!table.selectOne('table'))){
      const rows=table.select('tr').map((row)=>row.children().filter((cell)=>['td','th'].includes(cell.tag)).map(textOf)).filter((row)=>row.length);
      const index=rows.findIndex((row)=>{const columns=row.map(gradeColumn);return columns.includes('name')&&columns.includes('credit')&&columns.includes(original?'totalScore':'score');});
      if(index>=0){
        if(found)format();found=true;const headers=rows[index].map(gradeColumn),positions={};headers.forEach((label,index)=>{if(label){if(label in positions)format();positions[label]=index;}});
        if(!(original?['name','credit','usualScore','midtermScore','finalScore','skillScore','totalScore']:['name','credit','score','earnedCredit','gradePoint']).every((key)=>key in positions))format();
        for(const row of rows.slice(index+1)){
          if(row.every((value)=>!value)||row.length===1&&emptyGrades(row[0])||row.map(gradeColumn).join('|')===headers.join('|'))continue;if(row.length!==headers.length)format();
          const field=(key)=>positions[key]===undefined?'':row[positions[key]];if('index'in positions&&!/^\d+$/.test(field('index')))format();
          const [code,name]=splitCourse(field('name'));if(!name)format();const course={code:field('code')||code,name,attributes:{}};
          for(const key of ['credit','score','earnedCredit','gradePoint','usualScore','midtermScore','finalScore','skillScore','totalScore'])course[key]=numeric(field(key));
          for(const key of ['课程性质','类别','考核方式','修读方式','修读性质','考试性质','取得方式'])if(field(key))course.attributes[key]=field(key);courses.push(course);if(courses.length>1000)format();
        }
      }else if(!original){
        const index=rows.findIndex((row)=>row.some((value)=>summaryColumn(value)==='weightedAverage'));if(index<0)continue;
        const labels=rows[index].map(summaryColumn),positions={};labels.forEach((label,index)=>{if(label)positions[label]=index;});if(!['gpa','averageScore','weightedAverage','earnedCredit'].every((key)=>key in positions))continue;
        for(const row of rows.slice(index+1)){if(row.every((value)=>!value))continue;if(row.length!==labels.length)format();const summary={category:row[0]};for(const key of ['gpa','averageScore','weightedAverage','earnedCredit'])summary[key]=numeric(row[positions[key]]);summaries.push(summary);if(summaries.length>50)format();}
      }
    }
    // 人工决策沿用 parse_grades.dart：仅明确无成绩才算空；仅传上游合计，不自行计算。
    if(!courses.length&&!emptyGrades(text))format();const count=capture(text,/(?:成绩记录数|记录数)[：:]\s*(\d+)/);if(count!==''&&Number(count)!==courses.length)format();
    const pick=(label)=>capture(text,new RegExp(label+'[：:]\\s*([^\\s：:]+)'));
    const termName=capture(text,/学年学期[：:]\s*(\d{4}\s*[-–]\s*\d{4}\s*学年\s*第?\s*[一二12]\s*学期)/).replace(/\s+/g,'');
    const term=/^(\d{4})[-–]\d{4}学年第?([一二12])学期$/.exec(termName);
    return {empty:courses.length===0,courses,summaries,header:{loginId:pick('学号'),name:pick('姓名'),className:pick('行政班级'),termName,termId:term?term[1]+'-'+('一1'.includes(term[2])?'0':'1'):''}};
  };
  const grades=async({term})=>{
    let form=state.get('gradeForm');if(!form){const page=await get('/student/xscj.stuckcj.jsp?menucode=S40303','/frame/homes.action');expired(page);const rxnj=capture(page,/id="rxnj"[^>]*value="([^"]*)"/),nj=capture(page,/id="nj"[^>]*value="([^"]*)"/);if(!rxnj)format();form=JSON.stringify({rxnj,nj:nj||rxnj});state.set('gradeForm',form);}const parsedForm=parseJson(form);if(!parsedForm||typeof parsedForm!=='object')format();const {rxnj,nj}=parsedForm,[year,half]=term.id.split('-');
    const load=async(kind)=>{const body=`sjxz=sjxz3&ysyx=${kind}&zx=1&fx=0&wz=0&rxnj=${rxnj}&nj=${nj}&btnExport=%B5%BC%B3%F6&xn=${year}&xn1=${Number(year)+1}&xq=${half}&ysyxS=on&sjxzS=on&zxC=on&xsjd=1&menucode_current=S40303`;let page=await post('/student/xscj.stuckcj_data_exp.jsp',body,'/student/xscj.stuckcj.jsp?menucode=S40303');
      // 人工决策见 kingo_client.dart：导出只有空正文才回退数据页；406 不重试。
      if(page==='')page=await post('/student/xscj.stuckcj_data.jsp',body,'/student/xscj.stuckcj.jsp?menucode=S40303');expired(page);return gradePage(page,kind==='yscj');};
    return {effective:await load('yxcj'),original:await load('yscj')};
  };
  const bells=async({term})=>{
    if(!state.get('timetableOpened')){await get('/public/SchoolTimetable.jsp');state.set('timetableOpened','1');}
    const [year,half]=term.id.split('-'),page=await post('/public/SchoolTimetable.show.jsp',`menucode=&xn=${year}&xq_m=${half}&is_ssxq=0&btnQry=%BC%EC%CB%F7`,'/public/SchoolTimetable.jsp');expired(page);if(!page.includes('作息时间'))format();
    const escaped=sxd.school.name.replace(/[.*+?^${}()|[\]\\]/g,'\\$&'),termName=(capture(page,new RegExp(escaped+'([^<]*作息时间)'))||(/作息时间[\s\S]{0,40}/.exec(page)?.[0]??'')).replace(/\s+/g,'');
    if(page.includes('未设置作息时间'))return {empty:true,periods:[],message:'教务系统当前学期未设置作息时间',termName};
    const periods=[];let part='';
    for(const row of page.match(/<tr[\s\S]*?<\/tr>/gi)??[]){const cells=(row.match(/<t[dh][\s\S]*?<\/t[dh]>/gi)??[]).map((cell)=>cell.replace(/<[^>]+>/g,'').replace(/&nbsp;|&#160;|&ensp;/g,' ').replace(/\s+/g,' ').trim());if(!cells.length||cells[0]==='上课节次')continue;let period,start,end;if(/^\d+$/.test(cells[0])&&cells.length>=3){[period,start,end]=cells;}else if(cells.length>=4&&/^\d+$/.test(cells[1])){[part,period,start,end]=cells;}else continue;if(!start&&!end)continue;periods.push({period:Number(period),dayPart:({'上午':'morning','下午':'afternoon','晚上':'evening'})[part]??'',start,end});}
    if(!periods.length)format();return {empty:false,periods,message:'',termName};
  };
  defineAdapter({login,refreshCaptcha:()=>captcha(),profile:async()=>{const text=await get('/frame/home/js/SetMainInfo.jsp','/frame/homes.action');expired(text);return profileOf(text);},terms,schedule,grades,bells});
})();
