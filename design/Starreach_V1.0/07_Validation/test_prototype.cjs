/* Offline state-level tests in a simulated DOM shell. NOT browser/visual tests. */
const vm=require('node:vm'),fs=require('node:fs'),path=require('node:path'),assert=require('node:assert/strict');
let stored={},html='',node={get innerHTML(){return html},set innerHTML(x){html=x},scrollTop:0,focus(){},select(){}};
let timer=0;const context={console,URL,URLSearchParams,structuredClone,location:{search:''},innerWidth:1280,matchMedia:()=>({matches:false}),
 localStorage:{getItem:k=>stored[k]||null,setItem:(k,v)=>stored[k]=v},document:{querySelector:s=>s==='#app'||s==='.main'||s==='#query'?node:null,documentElement:{dataset:{}},addEventListener(){},activeElement:null},
 setInterval:()=>++timer,setTimeout:()=>++timer,clearTimeout(){},navigator:{clipboard:{writeText:()=>Promise.resolve()}}};
vm.createContext(context);
const root=path.resolve(__dirname,'..');vm.runInContext(fs.readFileSync(path.join(root,'04_Prototype/app.js'),'utf8'),context);
function run(s){return vm.runInContext(s,context)}
function t(name,code){try{code();console.log('PASS',name)}catch(e){console.log('FAIL',name,e.message);process.exitCode=1}}
t('home renders brand and search',()=>{assert(html.includes('星域'));assert(html.includes('搜索或输入网址'))});
t('url normalization',()=>{assert.equal(run("parseUrl('example.com')"),'https://example.com/');assert.equal(run("parseUrl('javascript:alert(1)')"),null);assert.equal(run("parseUrl('https://user:pass@example.com')"),null);assert(run("parseUrl('Hello world')").includes('Hello%20world'))});
t('navigate and history',()=>{run("navigate('example.com')");assert.equal(run('view'),'web');assert.equal(run('current().url'),'https://example.com/');assert.equal(run('db.history[0].url'),'https://example.com/')});
t('back and forward',()=>{run('traverse(-1)');assert.equal(run('current().url'),'');run('traverse(1)');assert.equal(run('current().url'),'https://example.com/')});
t('new tab / activate / close',()=>{const n=run('db.tabs.length');run('newTab()');assert.equal(run('db.tabs.length'),n+1);run('removeTab(current().id)');assert.equal(run('db.tabs.length'),n);run('activate(1)');assert.equal(run('db.active'),1)});
t('search and only local suggestions',()=>{run("query='chromium'; searchOpen=true;render()");assert(html.includes('Chromium 项目'));run("searchOpen=false;render()")});
t('bookmarks folder navigation and filtering',()=>{run("page('bookmarks');action('folder:2')");assert.equal(run('folder'),'2');assert(html.includes('Chromium 项目'));run("filter='不存在';render()");assert(html.includes('暂无书签'));run("filter='';render()")});
t('bookmark sort and add',()=>{run("page('web');navigate('example.org');addBookmark()");assert(run("db.bookmarks.some(b=>b.url==='https://example.org/')"));assert.equal(run("filtered([{name:'b'},{name:'a'}]).length"),2);run("filter='';sort='名称升序'");assert.equal(run("filtered([{name:'b'},{name:'a'}])[0].name"),'a')});
t('bookmark move and rename state',()=>{run("editing=4;action('moveto:1')");assert.equal(run("db.bookmarks.find(b=>b.id===4).folder"),'1');run("action('moveto:2')");assert.equal(run("db.bookmarks.find(b=>b.id===4).folder"),'2')});
t('history clear confirmation and action',()=>{run("page('history');action('clearHistory')");assert.equal(run('modal'),'clearHistory');assert(run('db.history.length')>0);run("action('closeModal')");assert(run('db.history.length')>0);run("action('doClearHistory')");assert.equal(run('db.history.length'),0)});
t('download pause resume and failure retry',()=>{run("action('download:1')");assert.equal(run("db.downloads.find(d=>d.id===1).status"),'已暂停');run("action('download:1')");assert.equal(run("db.downloads.find(d=>d.id===1).status"),'下载中');run("action('download:4')");assert.equal(run("db.downloads.find(d=>d.id===4).status"),'下载中')});
t('theme and local persisted settings',()=>{run("action('setTheme:dark')");assert.equal(context.document.documentElement.dataset.theme,'dark');assert.equal(JSON.parse(stored['starreach-v1']).theme,'dark');let prev=run('db.tracking');run("action('toggle:tracking')");assert.equal(run('db.tracking'),!prev)});
t('incognito navigation does not write normal history',()=>{let n=run('db.history.length');run("newTab('private');navigate('secret.example.com')");assert.equal(run('db.history.length'),n);assert(!stored['starreach-v1'].includes('secret.example.com'));run("removeTab(current().id)");assert.equal(run('mode'),'normal');assert.equal(run('privateTabs.length'),0)});
t('exception, permission and split state',()=>{run("navigate('example.com');action('showError:tls')");assert(html.includes('连接不安全'));run("action('permissionPrompt')");assert(html.includes('网站权限请求'));run("action('denyPermission')");assert.equal(run('modal'),'');run("problem='';action('split')");assert.equal(run('split'),true)});
t('all screen builders render without throw',()=>{for(let v of ['home','tabs','bookmarks','history','downloads','privacy','settings','web','reader','extensions','sync']){run("page("+JSON.stringify(v)+")");assert(html.length>1000)}});
console.log('State-level checks complete.');
