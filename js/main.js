{
const $=s=>document.querySelector(s),$$=s=>[...document.querySelectorAll(s)];
const reduce=matchMedia('(prefers-reduced-motion: reduce)').matches;

/* colour palettes */
const EM={a:'255,74,46',l:'255,140,110'};
const PALS={original:{img:'img/hero-natural.webp',acc:'#ff3d1f'},green:{img:'img/hero-natural.webp',acc:'#3cf08a'}};
const heroImg=document.querySelector('#frame img');
const applyPal=k=>{if(!PALS[k])k='original';const P=PALS[k];document.documentElement.dataset.pal=k;
 if(!heroImg.src.endsWith(P.img))heroImg.src=P.img;
 const ar=getComputedStyle(document.documentElement).getPropertyValue('--ar').trim();EM.a=ar;EM.l=ar.split(',').map(v=>Math.round(+v+(255-v)*.4)).join(',');
 window.curAccent=P.acc;if(window.byteRecolor)window.byteRecolor(P.acc);
 $$('#pal button').forEach(b=>b.setAttribute('aria-pressed',b.dataset.p===k?'true':'false'));
 try{localStorage.setItem('dgt-pal',k)}catch(_){}};
let startPal='original';try{startPal=localStorage.getItem('dgt-pal')||'original'}catch(_){}
applyPal(startPal);
Object.values(PALS).forEach(P=>{const im=new Image();im.src=P.img});
$$('#pal button').forEach(b=>b.addEventListener('click',e=>{const k=b.dataset.p;if(document.documentElement.dataset.pal===k)return;
 const go=()=>applyPal(k);
 if(!document.startViewTransition||reduce){go()}else{const x=e.clientX,y=e.clientY,r=Math.hypot(Math.max(x,innerWidth-x),Math.max(y,innerHeight-y));
  const vt=document.startViewTransition(go);vt.ready.then(()=>document.documentElement.animate({clipPath:[`circle(0px at ${x}px ${y}px)`,`circle(${r}px at ${x}px ${y}px)`]},{duration:750,easing:'cubic-bezier(.2,.7,.2,1)',pseudoElement:'::view-transition-new(root)'})).catch(()=>{})}
 const names={original:'Red mode. Bold!',green:'Green mode. Hacker vibes!'};
 if(window.byteSay)window.byteSay(names[k],2600)}));
const hover=matchMedia('(hover:hover)').matches;

/* content */
const tools=["CrowdStrike","Intune","ManageEngine","PowerShell","Jira JSM","BigQuery","Python","Playwright","Microsoft 365","SharePoint","DUO","Splunk","Elasticsearch","Wireshark","Nmap","Burp Suite","Metasploit","Kali Linux","Nessus","Claude API"];
$('#marq').innerHTML=[0,1].map(()=>tools.map(t=>`<span>${t}</span>`).join('')).join('');

const builds=[
 ["Peripheral ticket automation","Agentic Python service that resolves peripheral request tickets in Jira on a schedule: it verifies the requester in BigQuery, routes the ticket and notifies people through Gmail.","Geotab"],
 ["Security triage and remediation","Investigated security and IT incidents with CrowdStrike, DUO and ManageEngine, and handled alert triage and vulnerability remediation through ManageEngine.","Geotab"],
 ["Onboarding task automation","Onboarding and offboarding tickets carried 10 to 16 identical tasks typed by hand. I spot bottlenecks like that and build automation to remove them.","Give and Go"],
 ["New hire setup guide","An animated, narrated HTML walkthrough of sign-in, MFA, VPN, Outlook, OneDrive and ERP access.","Give and Go"],
 ["IT asset inventory","Ownership and device lifecycle records kept accurate in Jira Assets (ITAM and JAM) across global offices.","Geotab"],
 ["Compliance dashboards","Security compliance dashboards in BigQuery, built with SQL, that report status and flag noncompliant devices for remediation.","Geotab"],
 ["AI threat hunting study","Evaluated AI-driven security platforms against simulated attacks in Splunk and Elasticsearch, written up as an executive report.","Lambton College"]
];
$('#carousel').innerHTML=builds.map((b,i)=>`<div class="cc"><span class="ix">${String(i+1).padStart(2,'0')}</span><h3>${b[0]}</h3><p>${b[1]}</p><small>${b[2]}</small></div>`).join('');

const stops=[
 {y:"2018",t:"Bachelor of Engineering, Electronics and Communication",o:"APJ Abdul Kalam Technological University · India · 2018 to 2022",l:["Systems, signals and problem solving"]},
 {y:"2023",t:"PG Diploma, Cybersecurity and Computer Forensics",o:"Lambton College · Canada · 2023 to 2025",l:["Dean's Honour List","AI threat hunting study in Splunk and Elasticsearch","Nessus, Nmap, Wireshark, Burp Suite, Metasploit, Kali"]},
 {y:"2025",t:"IT Support Specialist Intern",o:"Geotab · Sept 2025 to May 2026",l:["Supported a global workforce on Windows and macOS","Triaged incidents with CrowdStrike, DUO and ManageEngine; alert triage and vulnerability remediation through ManageEngine","Built the EUM AI agent, onboarding and offboarding automation, a ManageEngine toolkit and peripheral ticket automation"]},
 {y:"2026",t:"Service Delivery Analyst",o:"Give and Go · since May 2026",cur:1,l:["End user support with plain-language ticket updates","Onboarding, SOPs and process automation","New hire setup guide"]},
 {y:"Next",t:"Security operations meets AI automation",o:"in progress",l:["CompTIA Security+","14-week agentic AI course","More agents that do the repetitive work"]}
];
$('#track').innerHTML=stops.map(s=>`<article class="stop${s.cur?' cur':''}" data-a="stop"><div class="yr">${s.y}</div><h3>${s.t}</h3><div class="org">${s.o}</div><ul>${s.l.map(x=>`<li>${x}</li>`).join('')}</ul></article>`).join('');

const groups=[
 ["// security",["CrowdStrike","DUO","Alert triage","Vulnerability remediation","Splunk","Elasticsearch","Nessus","Nmap","Wireshark","Burp Suite","Metasploit","Kali Linux"]],
 ["// endpoint + identity",["Microsoft Intune","ManageEngine MDM","Microsoft 365","SharePoint","Windows","macOS","MFA and VPN"]],
 ["// automation + code",["Python","PowerShell","Playwright","REST APIs","OAuth 2.0","Google Chat webhooks","Google Secret Manager","BigQuery"]],
 ["// ai + product",["Claude API","Claude Code","AI agents","VirusTotal API","HTML, CSS, JavaScript","Remotion"]],
 ["// service management",["Jira Service Management","ITAM and JAM","Onboarding and offboarding","Incident documentation","Audit readiness"]],
 ["// ways of working",["Calm under pressure","Clear user communication","Writing SOPs and guides","Escalation to SOC"]]
];
$('#groups').innerHTML=groups.map(g=>`<div class="grp" data-a="grp"><h3>${g[0]}</h3><div>${g[1].map(x=>`<span>${x}</span>`).join('')}</div></div>`).join('');

/* copy email */
/* Ask David: Byte and the contact button open the AI twin in a side panel.
   Works with or without motion; Byte keeps its own jump, spin and tips. */
(()=>{const panel=$('#twin'),frame=$('#twinFrame'),full=$('#twinFull'),TW='https://ask.davidsongeorgethomas.com/';let opener=null;
 const url=()=>TW+(document.documentElement.dataset.pal==='green'?'?pal=green':'');
 const open=e=>{opener=e&&e.currentTarget||null;const u=url();if(frame.getAttribute('src')!==u)frame.src=u;full.href=u;panel.inert=false;panel.classList.add('open');$('#twinClose').focus()};
 const close=()=>{panel.classList.remove('open');panel.inert=true;if(opener)opener.focus()};
 $('#byte').addEventListener('click',open);$$('#askTwin,#askTwin2').forEach(b=>b.addEventListener('click',open));$('#twinClose').addEventListener('click',close);
 addEventListener('keydown',e=>{if(e.key==='Escape'&&panel.classList.contains('open'))close()});
})();
$('#copyMail').addEventListener('click',async e=>{const b=e.currentTarget;try{await navigator.clipboard.writeText('davidsongeorgethomass@gmail.com');b.textContent='Copied'}catch(_){b.textContent='Select it'}setTimeout(()=>b.textContent='Copy',1800)});
/* demo static states */
const chatEl=$('#chat');
const chatQ="New hire starts Monday and can't set up MFA on their phone. What do I do?";
const chatA="Follow the MFA re-registration SOP: verify identity by callback, reset their MFA method, then walk them through enrolling the Authenticator app again.";
const setChat=st=>{chatEl.innerHTML=`<div class="msg u">${chatQ}</div>`+(st===1?`<div class="msg a"><span class="typing"><i></i><i></i><i></i></span></div>`:st===2?`<div class="msg a">${chatA}<span class="src">source: service desk SOP library</span></div>`:'')};
setChat(2);
$('#sops').innerHTML=Array.from({length:24},(_,i)=>`<i class="${i===13?'hit':''}"></i>`).join('');
const pipe=$('#pipe'),psvg=$('#pipeSvg'),sts=$$('#pipe .st');
const pts=[[.14,.24],[.5,.24],[.86,.24],[.86,.76],[.5,.76]];
const drawPipe=()=>{const W=pipe.clientWidth,H=pipe.clientHeight;const d=pts.map((p,i)=>(i?'L':'M')+(p[0]*W).toFixed(1)+' '+(p[1]*H).toFixed(1)).join(' ');psvg.setAttribute('viewBox',`0 0 ${W} ${H}`);psvg.innerHTML=`<path d="${d}" fill="none" style="stroke:var(--line)" stroke-width="2" stroke-dasharray="4 6"/><path id="pLit" d="${d}" fill="none" style="stroke:var(--red)" stroke-width="2.5"/><circle id="tok" r="7" style="fill:var(--red)" cx="${pts[0][0]*W}" cy="${pts[0][1]*H}"/>`};
const pipeRO=new ResizeObserver(drawPipe);pipeRO.observe(pipe);
const FLOWS={
 on:{st:[["Jira JSM","New hire ticket"],["SHI API","Order laptop + gear"],["Google Chat","Webhook reminder"],["Admin portal","Create credentials"],["Ready","Day one set"]],
  log:["<b>jira</b> onboarding ticket received","<b>shi</b> laptop and accessories ordered","<b>gchat</b> reminder: create credentials","<b>admin</b> account created by the team","<b>done</b> new hire ready for day one"]},
 off:{st:[["Jira JSM","Exit ticket"],["Discover","MDM + ITAM"],["MDM","Wipe devices"],["Endpoint Central","Remove computer"],["ITAM","Unassign assets"]],
  log:["<b>jira</b> offboarding ticket received","<b>discover</b> devices found in MDM and ITAM","<b>mdm</b> devices wiped and deprovisioned","<b>agent</b> removed from Endpoint Central","<b>itam</b> assets unassigned, back to inventory"]}};
let flow='on',logLines=FLOWS.on.log;
const logEl=$('#log');
const setFlow=f=>{flow=f;logLines=FLOWS[f].log;sts.forEach((el,i)=>el.innerHTML=`<b>${FLOWS[f].st[i][0]}</b><span>${FLOWS[f].st[i][1]}</span>`);$$('#ftabs button').forEach(b=>b.setAttribute('aria-pressed',b.dataset.f===f?'true':'false'))};
setFlow('on');logEl.innerHTML=logLines.slice(-3).map(l=>`<div>${l}</div>`).join('');
$$('#ftabs button').forEach(b=>b.addEventListener('click',()=>{setFlow(b.dataset.f);logEl.innerHTML=logLines.slice(-3).map(l=>`<div>${l}</div>`).join('');if(window.plRestart)window.plRestart()}));

/* ManageEngine terminal (sample data) */
const term=$('#term');
const TL=[["cmd","$ me delete-by-email leaver@example.com"],["i","› Searching MDM devices…   2 found"],["i","› Searching ITAM assets…   3 found"],["t","  #  Serial      Type      Source"],["t","  1  SAMPLE-A1   macOS     MDM+ITAM"],["t","  2  SAMPLE-B2   Android   MDM"],["t","  3  SAMPLE-C3   Monitor   ITAM only"],["d","DRY RUN · would delete 3 devices (MDM + Agent + ITAM)"],["cmd","$ me delete-by-email leaver@example.com --execute --wipe 1"],["o","[MDM]   deprovisioned · corporate wipe  ✓"],["o","[Agent] removed from Endpoint Central   ✓"],["o","[ITAM]  unassigned · Inventory - Used   ✓"],["ok","DELETE-BY-EMAIL COMPLETE · succeeded 3"]];
const renderTerm=n=>{term.innerHTML=TL.slice(0,n).map(([c,t])=>`<div class="${c}">${t}</div>`).join('')};
renderTerm(TL.length);

/* ring geometry */
const car=$('#carousel'),cards=$$('.cc'),N=cards.length;
let radius=0;
const placeRing=()=>{const w=cards[0].offsetWidth;radius=Math.round((w/2)/Math.tan(Math.PI/N))+40;cards.forEach((c,i)=>c.style.transform=`rotateY(${i*360/N}deg) translateZ(${radius}px)`)};
const ringRO=new ResizeObserver(placeRing);ringRO.observe($('#stage'));
const ring={a:0,spin:0};
const setRing=()=>{car.style.transform=`translateZ(${-radius}px) rotateX(-6deg) rotateY(${ring.a+ring.spin}deg)`};
const step=d=>{ring.a-=d*360/N;if(window.gsap&&!reduce)gsap.to(ring,{spin:0,duration:0});setRing()};
setRing();

const finalStatic=()=>{$('#boot').remove();$('#score').textContent='92';$('#arc').style.strokeDashoffset=326.7*(1-.92);$$('#checks div').forEach(d=>d.classList.add('on'));$$('.bar i').forEach(b=>b.style.width=b.dataset.w+'%');$('#atsN').textContent='88';$$('.meter .v').forEach((v,i)=>v.textContent=[80,72][i]);$('#sheet').classList.add('tuned');$('#tpl span').classList.add('sel');sts.forEach(s=>s.classList.add('lit'));$('#pill').style.display='none';
 $('#prev').onclick=()=>step(-1);$('#next').onclick=()=>step(1)};

if(!window.gsap||reduce){finalStatic();}
else{
gsap.registerPlugin(ScrollTrigger,SplitText);
const lenis=new Lenis({lerp:.085});
lenis.on('scroll',ScrollTrigger.update);
gsap.ticker.add(t=>lenis.raf(t*1000));gsap.ticker.lagSmoothing(0);
$$('a[href^="#"]').forEach(a=>a.addEventListener('click',e=>{const id=a.getAttribute('href');const el=id==='#top'?0:$(id);if(el!==null){e.preventDefault();lenis.scrollTo(el,{offset:0,duration:1.6})}}));

/* boot: counts real image loading, then wipes away */
const imgs=$$('img'),bootN=$('#bootN'),bootBar=$('#bootBar'),bootLine=$('#bootLine');
const lines=['booting agents','loading portrait','arming embers','agents online'];
const prog={v:0};let target=0;
const tick=()=>{target=imgs.filter(i=>i.complete).length/imgs.length*100};
imgs.forEach(i=>i.complete||i.addEventListener('load',tick,{once:true}));tick();
lenis.stop();
const bootT=gsap.to(prog,{v:100,duration:1.6,ease:'power2.inOut',onUpdate:()=>{const v=Math.round(Math.min(prog.v,target+20));bootN.textContent=v;bootBar.style.width=v+'%';bootLine.textContent=lines[Math.min(3,Math.floor(v/26))]},onComplete:start});
setTimeout(()=>{if(bootT.isActive())bootT.progress(1)},3500);

function start(){
 const tl=gsap.timeline({defaults:{ease:'expo.out'},onComplete:()=>lenis.start()});
 tl.to('#boot',{clipPath:'inset(0 0 100% 0)',duration:1,ease:'expo.inOut'})
  .set('#boot',{display:'none'})
  .from('.glow',{scale:.3,opacity:0,duration:2},'-=.5')
  .from('#frame',{y:120,opacity:0,rotateX:14,duration:1.6},'<.15')
  .from('.ring',{scale:.4,opacity:0,duration:1.6},'<.2');
 const nm=new SplitText('#name',{type:'words,chars',charsClass:'ch',mask:'words'});
 tl.from(nm.chars,{yPercent:110,duration:1.1,stagger:.02},'<.1')
  .from('.hello,.sub,.intro p,.cta',{y:30,opacity:0,duration:1,stagger:.08},'<.3')
  .from('.stats>div',{x:40,opacity:0,duration:1,stagger:.1},'<.1')
  .from('#pill',{y:60,opacity:0,duration:1},'<.2')
  .from('#nav',{y:-40,opacity:0,duration:1},'<')
  .add(()=>agentsOn&&agents.forEach(a=>a.go()),'-=.6');
}

/* hero scroll and pointer parallax */
const heroTL=gsap.timeline({scrollTrigger:{trigger:'.hero',start:'top top',end:'bottom top',scrub:true}});
heroTL.to('#frame',{yPercent:12,ease:'none'},0).to('.intro',{yPercent:-25,opacity:.2,ease:'none'},0).to('.glow',{scale:1.4,opacity:.4,ease:'none'},0);
if(hover){
 const tilt={x:0,y:0};const rx=v=>{tilt.y=v;gsap.to('#frame',{rotateY:tilt.y,rotateX:tilt.x,duration:.8,ease:'power3',overwrite:'auto'})},ry=v=>{tilt.x=v};
 $('.hero').addEventListener('pointermove',e=>{const nx=e.clientX/innerWidth-.5,ny=e.clientY/innerHeight-.5;ry(-ny*8);rx(nx*12)});
}

/* embers */
const cv=$('#embers'),cx=cv.getContext('2d');let P=[],W=0,H=0,emOn=true;
const sizeC=()=>{const r=Math.min(devicePixelRatio||1,2);W=cv.clientWidth;H=cv.clientHeight;cv.width=W*r;cv.height=H*r;cx.setTransform(r,0,0,r,0,0);P=Array.from({length:Math.round(Math.min(140,W/9))},()=>mk(true))};
const mk=init=>({x:Math.random()*W,y:init?Math.random()*H:H+10,r:Math.random()*2.2+.4,vy:-(Math.random()*.6+.2),vx:(Math.random()-.5)*.3,a:Math.random()*.8+.2,ph:Math.random()*6.28});
const emRO=new ResizeObserver(sizeC);emRO.observe(cv);
gsap.ticker.add(()=>{if(!emOn)return;cx.clearRect(0,0,W,H);cx.globalCompositeOperation='lighter';for(const p of P){p.ph+=.02;p.x+=p.vx+Math.sin(p.ph)*.25;p.y+=p.vy;if(p.y<-10)Object.assign(p,mk(false));const g=cx.createRadialGradient(p.x,p.y,0,p.x,p.y,p.r*4);g.addColorStop(0,`rgba(${EM.l},${p.a})`);g.addColorStop(1,`rgba(${EM.a},0)`);cx.fillStyle=g;cx.beginPath();cx.arc(p.x,p.y,p.r*4,0,6.28);cx.fill()}});
ScrollTrigger.create({trigger:'.hero',start:'top bottom',end:'bottom top',onToggle:s=>emOn=s.isActive});

/* AI agents that patrol the page */
/* AI agents: each one stands for a real automation, patrols the hero, and takes you to its project when clicked */
const agLayer=$('#agents');const claimed=new Set();
const defs=[["phish-scan","#35d07f","checks emails","#demoPhish","Phish Checker"],["onboard-bot","#58a6ff","onboards hires","#demoPipe","Onboarding automation"],["me-cli","#ff7ab6","offboards devices","#demoMe","ManageEngine automation"],["resume-ai","#ffb02e","tailors resumes","#demoAts","Resume Studio"],["sop-agent","#c58bff","answers from SOPs","#demoChat","EUM AI agent"]];
let agentsOn=true,inHero=true;
const agents=defs.map(([name,col,verb,target,proj],k)=>{
 const el=document.createElement('button');el.type='button';el.className='ag';el.setAttribute('aria-label',`Go to ${proj}`);el.innerHTML=`<svg viewBox="0 0 18 18"><path d="M2 1l13 7-6 1.5L6 16z" fill="${col}" stroke="#0b0808" stroke-width="1.2"/></svg><span style="background:${col}">${name}</span>`;
 const box=document.createElement('div');box.className='box';box.style.borderColor=col;box.innerHTML=`<em style="background:${col}">${name} · ${verb} · click me</em>`;
 agLayer.append(box,el);
 el.addEventListener('click',()=>{const t=$(target);if(t)lenis.scrollTo(t,{offset:-120,duration:1.8});gsap.fromTo(t,{boxShadow:`0 0 0 0 ${col}`},{boxShadow:`0 0 0 3px ${col}`,duration:.4,delay:1.7,yoyo:true,repeat:3})});
 gsap.set(el,{x:innerWidth*(.2+k*.2),y:innerHeight*.5});
 const a={el,box,t:null,go(){
  inHero=scrollY<$('.hero').offsetHeight*.65;
  if(!agentsOn||!inHero){gsap.to(agLayer,{autoAlpha:0,duration:.3});return}
  gsap.to(agLayer,{autoAlpha:1,duration:.3});
  const vis=$$('.hero [data-a],.hero .btn,.hero .stats>div,.hero .hello,.hero .sub').filter(n=>{const r=n.getBoundingClientRect();return r.width>20&&r.top>70&&r.bottom<innerHeight-60&&r.left>0&&r.right<innerWidth});
  if(a.n)claimed.delete(a.n);const free=vis.filter(v=>!claimed.has(v)&&![...claimed].some(c=>c.contains(v)||v.contains(c)));
  const n=free.length?free[Math.floor(Math.random()*free.length)]:null;a.n=n;
  gsap.to(box,{opacity:0,duration:.25});
  if(!n){a.t=gsap.delayedCall(1.5,a.go);return}
  claimed.add(n);
  const r=n.getBoundingClientRect();
  gsap.to(el,{x:r.left+r.width*(.3+Math.random()*.5),y:r.top+r.height*(.4+Math.random()*.4),duration:1.6+Math.random(),ease:'power2.inOut',onComplete:()=>{
   const r2=n.getBoundingClientRect();
   gsap.set(box,{x:r2.left-6,y:r2.top-6,width:r2.width+12,height:r2.height+12});
   gsap.fromTo(box,{opacity:0,scale:.96},{opacity:1,scale:1,duration:.3});
   a.t=gsap.delayedCall(2.4+Math.random()*1.6,a.go);
  }});
 }};
 return a;
});
const restart=()=>agents.forEach((a,i)=>{a.t&&a.t.kill();gsap.killTweensOf(a.el);claimed.clear();a.n=null;gsap.delayedCall(i*.2,a.go)});
ScrollTrigger.create({trigger:'.hero',start:'top top',end:'65% top',onToggle:s=>{inHero=s.isActive;gsap.to(agLayer,{autoAlpha:inHero&&agentsOn?1:0,duration:.35});if(inHero&&agentsOn)restart();else agents.forEach(a=>{a.t&&a.t.kill();gsap.killTweensOf(a.el)})}});
$('#agToggle').addEventListener('click',()=>{agentsOn=!agentsOn;$('#pill').classList.toggle('off',!agentsOn);$('#agToggle').textContent=agentsOn?'Agents on':'Agents off';$('#pillTxt').textContent=agentsOn?'5 agents live · click one':'agents paused';gsap.to(agLayer,{autoAlpha:agentsOn?1:0,duration:.3});if(agentsOn)restart();else agents.forEach(a=>{a.t&&a.t.kill();gsap.killTweensOf(a.el)})});
ScrollTrigger.create({trigger:'#contact',start:'top 60%',onToggle:s=>gsap.to('#pill',{autoAlpha:s.isActive?0:1,duration:.3})});

/* nav */
ScrollTrigger.create({start:60,end:'max',onToggle:s=>$('#nav').classList.toggle('solid',s.isActive)});

/* marquee with scroll velocity */
const mq=gsap.to('#marq',{xPercent:-50,duration:36,ease:'none',repeat:-1});
ScrollTrigger.create({onUpdate:s=>{const v=s.getVelocity();gsap.to(mq,{timeScale:(v<0?-1:1)*(1+Math.min(Math.abs(v)/250,6)),duration:.25,overwrite:true,onComplete:()=>gsap.to(mq,{timeScale:v<0?-1:1,duration:1})})}});

/* about words */
const bl=new SplitText('#bigline',{type:'words',wordsClass:'w'});
bl.words.forEach(w=>{if(/cybersecurity|protecting|disappear/i.test(w.textContent))w.classList.add('hl')});
gsap.to(bl.words,{opacity:1,stagger:.1,ease:'none',scrollTrigger:{trigger:'#bigline',start:'top 80%',end:'bottom 45%',scrub:true}});
gsap.fromTo('#snowImg',{yPercent:-10},{yPercent:0,ease:'none',scrollTrigger:{trigger:'.snow',start:'top bottom',end:'bottom top',scrub:true}});
gsap.from('.snow',{clipPath:'inset(30% 20% 30% 20% round 22px)',duration:1.5,ease:'expo.out',scrollTrigger:{trigger:'.snow',start:'top 80%',once:true}});

/* titles and numbers */
$$('h2.disp').forEach(h=>{const s=new SplitText(h,{type:'words,chars',charsClass:'ch',mask:'words'});gsap.from(s.chars,{yPercent:110,rotate:8,duration:1,ease:'expo.out',stagger:.018,scrollTrigger:{trigger:h,start:'top 86%',once:true}})});
$$('.num').forEach(n=>gsap.from(n,{xPercent:-30,opacity:0,duration:1.2,ease:'expo.out',scrollTrigger:{trigger:n,start:'top 88%',once:true}}));

/* phish loop */
const ph=gsap.timeline({repeat:-1,repeatDelay:1.6,paused:true}),sc={v:0};
ph.call(()=>$$('#checks div').forEach(d=>d.classList.remove('on'))).set(sc,{v:0}).set('#arc',{strokeDashoffset:326.7}).call(()=>$('#score').textContent='0')
 .fromTo('.mail .sweep',{top:-46},{top:'100%',duration:1.6,ease:'power1.inOut'})
 .to(sc,{v:92,duration:2.4,ease:'power2.out',onUpdate:()=>$('#score').textContent=Math.round(sc.v)},'<.4')
 .to('#arc',{strokeDashoffset:326.7*(1-.92),duration:2.4,ease:'power2.out'},'<');
$$('#checks div').forEach((d,i)=>ph.call(()=>d.classList.add('on'),null,.6+i*.5));
ph.to({},{duration:2});
ScrollTrigger.create({trigger:'#demoPhish',start:'top 85%',end:'bottom 10%',onToggle:s=>s.isActive?ph.play():ph.pause()});

/* pipeline loop */
const pl=gsap.timeline({repeat:-1,repeatDelay:1.2,paused:true}),lp={p:0};
const tokAt=p=>{const path=$('#pLit'),tok=$('#tok');if(!path)return;const L=path.getTotalLength();path.style.strokeDasharray=L;path.style.strokeDashoffset=L*(1-p);const pt=path.getPointAtLength(L*p);tok.setAttribute('cx',pt.x);tok.setAttribute('cy',pt.y)};
pl.call(()=>{sts.forEach(s=>s.classList.remove('lit'));sts[0].classList.add('lit');logEl.innerHTML=`<div>${logLines[0]}</div>`;tokAt(0)}).set(lp,{p:0});
for(let i=0;i<4;i++){pl.to(lp,{p:(i+1)/4,duration:1,ease:'power2.inOut',onUpdate:()=>tokAt(lp.p)}).call(()=>{sts[i+1].classList.add('lit');logEl.insertAdjacentHTML('beforeend',`<div>${logLines[i+1]}</div>`);if(logEl.children.length>3)logEl.firstElementChild.remove()}).to({},{duration:.35})}
pl.to({},{duration:1.4});
pl.eventCallback('onRepeat',()=>setFlow(flow==='on'?'off':'on'));
window.plRestart=()=>pl.restart();
ScrollTrigger.create({trigger:'#demoPipe',start:'top 85%',end:'bottom 10%',onToggle:s=>s.isActive?pl.play():pl.pause()});

/* terminal loop */
const tm=gsap.timeline({repeat:-1,repeatDelay:2.5,paused:true});
tm.call(()=>renderTerm(0));
TL.forEach(([c,t])=>{if(c==='cmd'){const o={n:0};tm.call(()=>term.insertAdjacentHTML('beforeend','<div class="cmd"></div>')).to(o,{n:t.length,duration:t.length*.028,ease:'none',onUpdate:()=>{term.lastElementChild.textContent=t.slice(0,Math.round(o.n))}}).to({},{duration:.5})}
 else tm.call(()=>term.insertAdjacentHTML('beforeend',`<div class="${c}">${t}</div>`)).to({},{duration:c==='t'?.14:.5})});
tm.to({},{duration:2.5});
ScrollTrigger.create({trigger:'#demoMe',start:'top 85%',end:'bottom 10%',onToggle:s=>s.isActive?tm.play():tm.pause()});

/* ats loop */
const at=gsap.timeline({repeat:-1,repeatDelay:2,paused:true}),an={a:0,k:0,b:0},vs=$$('.meter .v'),bars=$$('.bar i');
at.call(()=>{$('#sheet').classList.remove('tuned');$$('#tpl span').forEach(s=>s.classList.remove('sel'))})
 .set(bars,{width:0}).set(an,{a:0,k:0,b:0})
 .fromTo('#sheet',{rotate:-4,y:20,opacity:0},{rotate:0,y:0,opacity:1,duration:.8,ease:'back.out(1.6)'})
 .call(()=>$('#sheet').classList.add('tuned'))
 .to(bars,{width:i=>bars[i].dataset.w+'%',duration:1.6,ease:'power3.out',stagger:.15})
 .to(an,{a:88,k:80,b:72,duration:1.6,ease:'power3.out',onUpdate:()=>{$('#atsN').textContent=Math.round(an.a);vs[0].textContent=Math.round(an.k);vs[1].textContent=Math.round(an.b)}},'<');
[0,1,2,1].forEach(n=>at.call(()=>$$('#tpl span').forEach((s,j)=>s.classList.toggle('sel',j===n)),null,'>+0.45'));
at.to({},{duration:1.5});
ScrollTrigger.create({trigger:'#demoAts',start:'top 85%',end:'bottom 10%',onToggle:s=>s.isActive?at.play():at.pause()});

/* chat loop */
const ct=gsap.timeline({repeat:-1,repeatDelay:2.5,paused:true}),sops=$$('#sops i');
ct.call(()=>{setChat(0);sops.forEach(s=>s.classList.remove('hit'));gsap.from('#chat .msg',{y:14,opacity:0,duration:.5})}).to({},{duration:1}).call(()=>setChat(1));
sops.forEach(s=>ct.call(()=>{sops.forEach(x=>x.classList.remove('hit'));s.classList.add('hit')},null,'>+0.06'));
ct.call(()=>{sops.forEach(x=>x.classList.remove('hit'));sops[13].classList.add('hit');setChat(2);gsap.from('#chat .msg.a',{y:14,opacity:0,duration:.5})},null,'>+0.1').to({},{duration:3});
ScrollTrigger.create({trigger:'#demoChat',start:'top 85%',end:'bottom 10%',onToggle:s=>s.isActive?ct.play():ct.pause()});

/* demo panels: 3D tilt in on scroll */
$$('.demo').forEach(d=>gsap.fromTo(d,{rotateX:18,y:80,transformPerspective:1200,opacity:.3},{rotateX:0,y:0,opacity:1,ease:'none',scrollTrigger:{trigger:d,start:'top bottom',end:'top 55%',scrub:true}}));

/* ring: scroll, drag and arrows */
ScrollTrigger.create({trigger:'#builds',start:'top bottom',end:'bottom top',onUpdate:s=>{ring.spin=-s.progress*200;setRing()}});
gsap.from('#stage',{scale:.6,opacity:0,duration:1.6,ease:'expo.out',scrollTrigger:{trigger:'#stage',start:'top 75%',once:true}});
const turn=d=>gsap.to(ring,{a:ring.a-d*360/N,duration:1,ease:'power3.out',onUpdate:setRing});
$('#prev').onclick=()=>turn(-1);$('#next').onclick=()=>turn(1);
let drag=null;
$('#stage').addEventListener('pointerdown',e=>{drag={x:e.clientX,a:ring.a};$('#stage').setPointerCapture(e.pointerId)});
$('#stage').addEventListener('pointermove',e=>{if(!drag)return;ring.a=drag.a+(e.clientX-drag.x)*.3;setRing()});
$('#stage').addEventListener('pointerup',()=>{if(!drag)return;drag=null;const s=360/N;gsap.to(ring,{a:Math.round(ring.a/s)*s,duration:.8,ease:'power3.out',onUpdate:setRing})});
$('#stage').style.touchAction='pan-y';

/* path: horizontal pin on wide screens */
const mm=gsap.matchMedia();
mm.add('(min-width:901px)',()=>{const tr=$('#track');const dist=()=>Math.max(0,tr.scrollWidth-innerWidth);
 const tw=gsap.to(tr,{x:()=>-dist(),ease:'none',scrollTrigger:{trigger:'#path',start:'top top',end:()=>'+='+dist(),pin:true,scrub:1,invalidateOnRefresh:true,onUpdate:s=>gsap.set('#railFill',{width:s.progress*100+'%'})}});
 gsap.utils.toArray('.stop').forEach(s=>gsap.from(s.querySelector('.yr'),{yPercent:60,opacity:0,ease:'none',scrollTrigger:{trigger:s,containerAnimation:tw,start:'left 95%',end:'left 60%',scrub:true}}));
 gsap.utils.toArray('.stop').forEach(s=>gsap.from(s,{rotateY:-38,z:-120,transformPerspective:1000,transformOrigin:'0% 50%',ease:'none',scrollTrigger:{trigger:s,containerAnimation:tw,start:'left 100%',end:'left 55%',scrub:true}}));
 return()=>tw.scrollTrigger&&tw.scrollTrigger.kill()});
mm.add('(max-width:900px)',()=>{$('#track').style.cssText='flex-direction:column;width:auto';gsap.set('#railFill',{width:'100%'});return()=>{$('#track').style.cssText=''}});

/* arsenal, beyond, contact */
gsap.from('.grp span',{y:20,opacity:0,duration:.5,ease:'back.out(2)',stagger:.012,scrollTrigger:{trigger:'#groups',start:'top 80%',once:true}});
gsap.fromTo('#suitImg',{yPercent:0},{yPercent:-6,ease:'none',scrollTrigger:{trigger:'.bfig',start:'top bottom',end:'bottom top',scrub:true}});
gsap.from('.bfig',{clipPath:'inset(25% 15% 25% 15% round 22px)',duration:1.5,ease:'expo.out',scrollTrigger:{trigger:'.bfig',start:'top 80%',once:true}});
gsap.from('.side>div',{x:40,opacity:0,duration:.9,ease:'expo.out',stagger:.12,scrollTrigger:{trigger:'.side',start:'top 85%',once:true}});
gsap.fromTo('.contact',{backgroundPosition:'50% 0%'},{backgroundPosition:'50% 100%',ease:'none',scrollTrigger:{trigger:'.contact',start:'top bottom',end:'bottom bottom',scrub:true}});

/* more 3D: timeline cards swing in, certificates flip up, contact cards tilt */
gsap.from('.certs li',{rotateX:-90,transformPerspective:800,transformOrigin:'50% 0%',opacity:0,duration:1,ease:'back.out(1.4)',stagger:.08,scrollTrigger:{trigger:'.certs',start:'top 88%',once:true}});
$$('.lk,.grp').forEach(c=>{c.addEventListener('pointermove',e=>{const r=c.getBoundingClientRect();gsap.to(c,{rotateY:(e.clientX-r.left-r.width/2)/r.width*10,rotateX:-(e.clientY-r.top-r.height/2)/r.height*10,transformPerspective:700,duration:.4})});c.addEventListener('pointerleave',()=>gsap.to(c,{rotateX:0,rotateY:0,duration:.7,ease:'elastic.out(1,.5)'}))});
gsap.from('.lk',{rotateY:-35,x:-40,opacity:0,transformPerspective:900,duration:1.2,ease:'expo.out',stagger:.12,scrollTrigger:{trigger:'.links',start:'top 88%',once:true}});

/* Byte: a little 3D security robot */
(()=>{if(!window.THREE)return;
 const wrap=$('#byte'),cvB=$('#byteCv'),bub=$('#bub');
 const R=new THREE.WebGLRenderer({canvas:cvB,alpha:true,antialias:true});R.setPixelRatio(Math.min(devicePixelRatio||1,2));
 const sc=new THREE.Scene(),cam=new THREE.PerspectiveCamera(30,1,.1,50);cam.position.set(0,.2,8.2);
 sc.add(new THREE.HemisphereLight(0xffffff,0x3a0e08,1.05));
 const dl=new THREE.DirectionalLight(0xffffff,.85);dl.position.set(3,4,5);sc.add(dl);
 const rim=new THREE.PointLight(0xff4a2e,2.4,12);rim.position.set(-2.6,1.2,-1.6);sc.add(rim);
 const M=(c,o)=>new THREE.MeshStandardMaterial(Object.assign({color:c,roughness:.42,metalness:.05},o||{}));
 const bot=new THREE.Group();sc.add(bot);
 const body=new THREE.Mesh(new THREE.SphereGeometry(.82,48,32),M(0xf4efec));body.scale.set(1,.9,.88);body.position.y=-1;bot.add(body);
 const shield=new THREE.Shape();shield.moveTo(0,.42);shield.quadraticCurveTo(.2,.34,.36,.34);shield.lineTo(.36,0);shield.quadraticCurveTo(.34,-.3,0,-.46);shield.quadraticCurveTo(-.34,-.3,-.36,0);shield.lineTo(-.36,.34);shield.quadraticCurveTo(-.2,.34,0,.42);
 const sh=new THREE.Mesh(new THREE.ExtrudeGeometry(shield,{depth:.06,bevelEnabled:true,bevelSize:.03,bevelThickness:.03,bevelSegments:3}),M(0xff4a2e,{emissive:0x5a0d02}));sh.scale.setScalar(.62);sh.position.set(0,-.95,.7);sh.rotation.x=-.12;bot.add(sh);
 const arms=[-1,1].map(d=>{const m=new THREE.Mesh(new THREE.SphereGeometry(.2,24,16),M(0xff4a2e));m.position.set(d*.86,-1.05,.1);bot.add(m);return m});
 const head=new THREE.Group();head.position.y=.42;bot.add(head);
 const skull=new THREE.Mesh(new THREE.SphereGeometry(1,48,32),M(0xf4efec));skull.scale.set(1.18,.92,.96);head.add(skull);
 const face=new THREE.Mesh(new THREE.SphereGeometry(1,48,32,Math.PI*.17,Math.PI*.66,Math.PI*.27,Math.PI*.44),M(0x150d0c,{roughness:.18,metalness:.3}));face.scale.set(1.2,.94,.985);head.add(face);
 const eyeM=M(0xff6a3d,{emissive:0xff4a2e,emissiveIntensity:1.2});
 const eyes=[-1,1].map(d=>{const e=new THREE.Mesh(new THREE.SphereGeometry(.12,24,16),eyeM);e.scale.set(1,1.5,.45);e.position.set(d*.34,.06,.93);head.add(e);return e});
 [-1,1].forEach(d=>{const c=new THREE.Mesh(new THREE.CircleGeometry(.1,24),new THREE.MeshBasicMaterial({color:0xff8f7a,transparent:true,opacity:.75}));c.position.set(d*.66,-.28,.74);c.lookAt(d*2,-.6,3);head.add(c)});
 [-1,1].forEach(d=>{const e=new THREE.Mesh(new THREE.CylinderGeometry(.2,.2,.16,28),M(0xff4a2e));e.rotation.z=Math.PI/2;e.position.set(d*1.16,0,0);head.add(e)});
 const stalk=new THREE.Mesh(new THREE.CylinderGeometry(.035,.035,.42,12),M(0x2a2220));stalk.position.y=1.05;head.add(stalk);
 const tipM=M(0xff4a2e,{emissive:0xff4a2e,emissiveIntensity:1});const tip=new THREE.Mesh(new THREE.SphereGeometry(.11,20,14),tipM);tip.position.y=1.3;head.add(tip);
 window.byteRecolor=hex=>{const c=new THREE.Color(hex);rim.color.copy(c);eyeM.emissive.copy(c);eyeM.color.copy(c).lerp(new THREE.Color(0xffffff),.25);tipM.color.copy(c);tipM.emissive.copy(c);sh.material.color.copy(c);sh.material.emissive.copy(c).multiplyScalar(.25);bot.traverse(o=>{if(o.isMesh&&o.userData.acc)o.material.color.copy(c)})};
 arms.forEach(a=>a.userData.acc=1);head.children.forEach(o=>{if(o.geometry&&o.geometry.type==='CylinderGeometry'&&o!==stalk)o.userData.acc=1});
 if(window.curAccent)window.byteRecolor(window.curAccent);
 const shadow=new THREE.Mesh(new THREE.CircleGeometry(.75,32),new THREE.MeshBasicMaterial({color:0x000000,transparent:true,opacity:.35}));shadow.rotation.x=-Math.PI/2;shadow.position.y=-1.95;sc.add(shadow);
 const size=()=>{const w=cvB.clientWidth,h=cvB.clientHeight;if(!w)return;R.setSize(w,h,false);cam.aspect=w/h;cam.updateProjectionMatrix()};
 const byteRO=new ResizeObserver(size);byteRO.observe(cvB);size();
 let px=0,py=0,blinkAt=2,t0=performance.now();
 addEventListener('pointermove',e=>{px=e.clientX/innerWidth*2-1;py=e.clientY/innerHeight*2-1});
 const loop=()=>{const t=(performance.now()-t0)/1000;
  bot.position.y=Math.sin(t*2)*.08;shadow.scale.setScalar(1-Math.sin(t*2)*.06);
  head.rotation.y+=((px*.7)-head.rotation.y)*.08;head.rotation.x+=((py*.35)-head.rotation.x)*.08;
  body.rotation.y=head.rotation.y*.3;arms.forEach((a,i)=>a.position.y=-1.05+Math.sin(t*2+i*Math.PI)*.05);
  tipM.emissiveIntensity=.6+Math.abs(Math.sin(t*3))*1.2;
  const b=t%blinkAt;const sy=b<.12?.15:1.5;eyes.forEach(e=>e.scale.y=sy);if(b<.02)blinkAt=2.5+Math.random()*2.5;
  R.render(sc,cam)};
 if(reduce){R.render(sc,cam)}else gsap.ticker.add(loop);
 let bubT=null;
 const say=(msg,hold)=>{bub.textContent=msg;gsap.killTweensOf(bub);gsap.fromTo(bub,{opacity:0,scale:.6,y:10},{opacity:1,scale:1,y:0,duration:.45,ease:'back.out(2)'});clearTimeout(bubT);bubT=setTimeout(()=>gsap.to(bub,{opacity:0,scale:.8,duration:.3}),hold||3800)};
 window.byteSay=say;
 const lines={top:"Hi! I'm Byte, Davidson's security sidekick.",about:"He moved from India to Canada in 2023.",work:"These six really run. The panels show how.",builds:"Drag the ring. Wheee!",path:"From signals to security, one stop at a time.",toolkit:"That's a lot of tools. I only know beep.",contact:"Say hi! Pick a card below."};
 Object.keys(lines).forEach(id=>{const el=document.getElementById(id);if(el)ScrollTrigger.create({trigger:el,start:'top 55%',end:'bottom 45%',onEnter:()=>say(lines[id]),onEnterBack:()=>say(lines[id])})});
 const tips=["Beep! Scanning for phish...","Dry run first. Always.","All clear. No threats here.","Tip: never reuse passwords.","Is MFA on? Good human.","Psst. The agents up top are clickable."];let ti=0;
 wrap.addEventListener('click',()=>{say(tips[ti++%tips.length],2600);if(reduce)return;gsap.timeline().to(bot.position,{y:.9,duration:.35,ease:'power2.out'}).to(bot.position,{y:0,duration:.5,ease:'bounce.out'});gsap.to(bot.rotation,{y:bot.rotation.y+Math.PI*2,duration:.85,ease:'power2.inOut'})});
 gsap.to(wrap,{opacity:1,y:0,duration:1,delay:2.6,ease:'back.out(1.6)',onComplete:()=>say(lines.top)});
 gsap.set(wrap,{y:80});
})();

/* cursor, magnetic buttons */
if(hover){
 const cu=$('.cursor'),xT=gsap.quickTo(cu,'x',{duration:.3,ease:'power3'}),yT=gsap.quickTo(cu,'y',{duration:.3,ease:'power3'});
 addEventListener('pointermove',e=>{cu.style.opacity=1;xT(e.clientX);yT(e.clientY)});
 $$('a,button,.cc,.demo').forEach(el=>{el.addEventListener('pointerenter',()=>cu.classList.add('big'));el.addEventListener('pointerleave',()=>cu.classList.remove('big'))});
 $$('.mag').forEach(b=>{b.addEventListener('pointermove',e=>{const r=b.getBoundingClientRect();gsap.to(b,{x:(e.clientX-r.left-r.width/2)*.3,y:(e.clientY-r.top-r.height/2)*.4,duration:.4,ease:'power3'})});b.addEventListener('pointerleave',()=>gsap.to(b,{x:0,y:0,duration:.7,ease:'elastic.out(1,.4)'}))});
}
addEventListener('load',()=>ScrollTrigger.refresh());
}
}
