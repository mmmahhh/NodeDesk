// NodeDesk 页面脚本：注入隐藏网页视图的 .defaultClient 世界。
// 只做三件事：同源请求（safeURL/request）、页面解析（parseFeed/parsePost）、正文清洗（sanitize）。
(() => {
  const ORIGIN = 'https://www.nodeseek.com';
  const fail = (code) => { throw new Error(code); };

  // R3：拒绝反斜杠、控制字符、协议相对路径；解析后核对 origin
  function safeURL(path) {
    if (typeof path !== 'string' || !/^\/(?!\/)/.test(path) || /[\\\x00-\x1f\x7f]/.test(path)) fail('BAD_PATH');
    const url = new URL(path, ORIGIN);
    if (url.origin !== ORIGIN) fail('BAD_PATH');
    return url.href;
  }

  const TEMP_SCRIPT = /<script id="temp-script" type="application\/json">([^<]+)<\/script>/;
  // 站点 JS 会删掉 temp-script，只能从原始 HTML 用正则取
  function decodeConfig(html) {
    const m = TEMP_SCRIPT.exec(html);
    if (!m) return null;
    const bytes = Uint8Array.from(atob(m[1].trim()), c => c.charCodeAt(0));
    return JSON.parse(new TextDecoder().decode(bytes));
  }
  const num = (s) => parseInt(String(s ?? '').replace(/[^\d]/g, ''), 10) || 0;

  // 站点 user 对象字段未在登录态实测（Task 10），这里归一成 member_id / member_name
  function normalizeUser(u) {
    if (!u || typeof u !== 'object') return null;
    const id = u.member_id ?? u.uid ?? u.id;
    const name = u.member_name ?? u.name ?? u.username;
    return (typeof id === 'number' && typeof name === 'string') ? { member_id: id, member_name: name } : null;
  }

  // R5：正文白名单清洗
  const ALLOWED = new Set(['P','A','IMG','PRE','CODE','BLOCKQUOTE','UL','OL','LI','TABLE','THEAD','TBODY','TR','TH','TD',
    'H1','H2','H3','H4','H5','H6','STRONG','EM','B','I','DEL','S','BR','HR','SPAN','DIV','SUP','SUB','DETAILS','SUMMARY','VIDEO','SOURCE']);
  const DROP = new Set(['SCRIPT','STYLE','IFRAME','FRAME','FRAMESET','OBJECT','EMBED','FORM','INPUT','BUTTON','TEXTAREA','SELECT',
    'BASE','META','LINK','SVG','MATH','TEMPLATE','NOSCRIPT','AUDIO','CANVAS']);
  const ATTRS = { A: ['href','title'], IMG: ['src','alt','title','width','height','class'], VIDEO: ['src','controls','poster'],
    SOURCE: ['src','type'], TD: ['colspan','rowspan'], TH: ['colspan','rowspan'],
    CODE: ['class'], PRE: ['class'], SPAN: ['class'], DIV: ['class'] };
  const URL_ATTRS = new Set(['href','src','poster']);
  function okURL(value, isMedia) {
    const v = String(value).trim();
    if (isMedia && /^data:image\/(png|gif|jpeg|webp);base64,/i.test(v)) return true;
    try {
      const u = new URL(v, ORIGIN);
      return u.protocol === 'https:' || u.protocol === 'http:';
    } catch { return false; }
  }
  // 终端颜色（NQ / TQ 测评报告）：站点把 ESC 写成 <span data-ansicode="27">，后面跟 [..m。
  // 在清洗前把整段代码按 SGR 重建成带 a-* 类名的 span（只用 textContent，不拼 HTML）。
  function renderAnsi(root) {
    root.querySelectorAll('code').forEach(code => {
      const marks = code.querySelectorAll('span[data-ansicode="27"]');
      if (!marks.length) return;
      marks.forEach(m => m.replaceWith('\x1b'));
      const text = code.textContent;
      const doc = code.ownerDocument;
      const st = {};
      const push = (chunk) => {
        chunk = chunk.replace(/\x1b/g, '');
        if (!chunk) return;
        const cls = [st.b && 'a-b', st.d && 'a-d', st.i && 'a-i', st.u && 'a-u',
          st.fg && 'a-fg' + st.fg, st.bg && 'a-bg' + st.bg].filter(Boolean).join(' ');
        if (!cls) { code.append(chunk); return; }
        const span = doc.createElement('span');
        span.className = cls;
        span.textContent = chunk;
        code.append(span);
      };
      code.textContent = '';
      const re = /\x1b\[([\d;]*)([A-Za-z])/g;
      let last = 0, m;
      while ((m = re.exec(text))) {
        push(text.slice(last, m.index));
        last = re.lastIndex;
        if (m[2] === 'm') applySGR(st, m[1]);
      }
      push(text.slice(last));
    });
  }
  function applySGR(st, params) {
    const codes = params === '' ? [0] : params.split(';').map(Number);
    for (let i = 0; i < codes.length; i++) {
      const c = codes[i];
      if (c === 0) { for (const k of Object.keys(st)) delete st[k]; }
      else if (c === 1) st.b = true;
      else if (c === 2) st.d = true;
      else if (c === 3) st.i = true;
      else if (c === 4) st.u = true;
      else if (c === 22) { st.b = false; st.d = false; }
      else if (c === 23) st.i = false;
      else if (c === 24) st.u = false;
      else if ((c >= 30 && c <= 37) || (c >= 90 && c <= 97)) st.fg = c;
      else if (c === 39) st.fg = 0;
      else if ((c >= 40 && c <= 47) || (c >= 100 && c <= 107)) st.bg = c;
      else if (c === 49) st.bg = 0;
      else if (c === 38 || c === 48) i += codes[i + 1] === 5 ? 2 : codes[i + 1] === 2 ? 4 : 1;   // 256 / 真彩色：不支持，跳过参数
    }
  }

  // 站点的「魔法标签页」（:::: tabs）。阅读区禁用 JS，改写成单选框 + label，
  // 由 reader.css 用 :has() 切换。只在清洗之后生成：标题取纯文本，正文是已清洗的子树。
  const TAB_PREFIX = 'ndt' + Math.random().toString(36).slice(2, 8);
  let tabSeq = 0;
  function buildTabs(root) {
    root.querySelectorAll('div.nsk-magic-tabs').forEach(box => {
      const doc = box.ownerDocument;
      const titles = [...box.querySelectorAll(':scope > .nsk-magic-tab-title')];
      const bodies = [...box.querySelectorAll(':scope > .nsk-magic-tab-body')];
      if (!bodies.length) return;
      const group = TAB_PREFIX + '-' + (++tabSeq);
      const out = doc.createElement('div');
      out.className = 'nd-tabs';
      const panels = doc.createElement('div');
      panels.className = 'nd-tab-panels';
      bodies.forEach((body, i) => {
        const input = doc.createElement('input');
        input.type = 'radio';
        input.name = group;
        input.id = group + '-' + i;
        if (i === 0) input.setAttribute('checked', '');
        const label = doc.createElement('label');
        label.htmlFor = input.id;
        label.textContent = (titles[i]?.textContent || '').trim() || '第 ' + (i + 1) + ' 页';
        out.append(input, label);
        const panel = doc.createElement('div');
        panel.className = 'nd-tab-body';
        panel.append(...body.childNodes);
        panels.append(panel);
      });
      out.append(panels);
      box.replaceWith(out);
    });
  }

  // 站点投票：<a href="javascript://void(0)" data-href="nsapp://vote?id=N">。规则同站点 vote.js：
  // 整页先取前 5 个 nsapp 链接（不论类型），再挑出投票
  const NSAPP = /^nsapp:\/\/(\w+)(\?\S+)$/;
  const MAX_NSAPP = 5;
  function findPolls(doc) {
    const polls = new Map();
    [...doc.querySelectorAll('.content-item[data-comment-id] article.post-content a[data-href^="nsapp://"]')]
      .slice(0, MAX_NSAPP).forEach(a => {
        const m = NSAPP.exec(a.getAttribute('data-href'));
        if (!m || m[1] !== 'vote') return;
        const raw = new URLSearchParams(m[2]).get('id');
        const id = /^\d+$/.test(raw ?? '') ? Number(raw) : 0;
        if (Number.isSafeInteger(id) && id > 0) polls.set(a, id);
      });
    return polls;
  }

  function sanitize(root, polls = new Map()) {
    renderAnsi(root);
    // 注释原样序列化，里面的文字可能伪装成投票占位：一律删掉
    const walker = root.ownerDocument.createTreeWalker(root, NodeFilter.SHOW_COMMENT);
    const comments = [];
    while (walker.nextNode()) comments.push(walker.currentNode);
    comments.forEach(c => c.remove());
    // 先删整棵危险子树，再处理其余元素（从后往前，保证展开未知标签时子节点仍会被检查）
    root.querySelectorAll([...DROP].join(',')).forEach(el => el.remove());
    const all = [...root.querySelectorAll('*')].reverse();
    for (const el of all) {
      if (!ALLOWED.has(el.tagName)) { el.replaceWith(...el.childNodes); continue; }
      const keep = ATTRS[el.tagName] || [];
      for (const a of [...el.attributes]) {
        const name = a.name.toLowerCase();
        if (!keep.includes(name)) { el.removeAttribute(a.name); continue; }
        if (URL_ATTRS.has(name) && !okURL(a.value, el.tagName !== 'A')) { el.removeAttribute(a.name); continue; }
        if (name === 'class') {
          // nd- 前缀留给 NodeDesk 自己生成的元素（投票占位、标签页），原文里的一律去掉
          const cls = a.value.split(/\s+/).filter(c => /^[\w-]{1,40}$/.test(c) && !c.startsWith('nd-')).join(' ');
          if (cls) el.setAttribute('class', cls); else el.removeAttribute('class');
        }
      }
    }
    // 投票链接换成占位，阅读页按占位渲染卡片；文字只用 textContent
    polls.forEach((id, a) => {
      if (!root.contains(a)) return;
      const mark = root.ownerDocument.createElement('span');
      mark.className = 'nd-poll-' + id;
      mark.textContent = 'nsapp://vote?id=' + id;
      a.replaceWith(mark);
    });
    buildTabs(root);
    return root.innerHTML;
  }

  function parseFeed(html) {
    const doc = new DOMParser().parseFromString(html, 'text/html');
    const lists = doc.querySelectorAll('ul.post-list:not(.topic-carousel-panel)');
    const config = decodeConfig(html);
    if (!lists.length || !config) fail('STRUCTURE');
    const seen = new Set(), pinned = [], normal = [];
    lists.forEach(ul => ul.querySelectorAll(':scope > li.post-list-item').forEach(li => {
      const a = li.querySelector('.post-title a[href^="/post-"]');
      const id = /\/post-(\d+)-/.exec(a?.getAttribute('href') || '')?.[1];
      const author = li.querySelector('.info-author a');
      if (!id || !author) fail('STRUCTURE'); // 有条目但关键结构变了，不能静默变成空列表
      if (seen.has(id)) return;
      seen.add(id);
      const cat = li.querySelector('a.post-category');
      const time = li.querySelector('.info-last-comment-time time');
      const title = li.querySelector('.post-title');
      const item = {
        postId: num(id), title: a.textContent.trim(),
        authorUid: num(/\/space\/(\d+)/.exec(author.getAttribute('href') || '')?.[1] ?? li.querySelector('img[data-uid]')?.getAttribute('data-uid')),
        authorName: author.textContent.trim(),
        views: num(li.querySelector('.info-views span')?.textContent),
        comments: num(li.querySelector('.info-comments-count span')?.textContent),
        lastCommenter: li.querySelector('.info-last-commenter a')?.textContent.trim() || null,
        lastActiveISO: time?.getAttribute('datetime') || null,
        lastActiveText: (time?.textContent || '').trim(),
        categoryKey: /\/categories\/([^/?#]+)/.exec(cat?.getAttribute('href') || '')?.[1] || '',
        categoryName: (cat?.textContent || '').trim(),
        isPinned: !!title?.querySelector('[title="置顶"]'),
        isAward: !!title?.querySelector('[title="精华"], use[href="#diamonds"]'),
        isLocked: !!title?.querySelector('[title*="锁定"], use[href="#lock"], use[href="#locking"]'),
      };
      (item.isPinned ? pinned : normal).push(item);
    }));
    let maxPage = 1, currentPage = 1;
    doc.querySelectorAll('.nsk-pager .pager-pos').forEach(e => { maxPage = Math.max(maxPage, num(e.textContent)); });
    const cur = doc.querySelector('.nsk-pager .pager-cur');
    if (cur) currentPage = num(cur.textContent) || 1;
    return {
      items: [...pinned, ...normal], currentPage, maxPage,
      config: {
        pageType: config.pageType ?? null, user: normalizeUser(config.user),
        allCategory: Array.isArray(config.allCategory)
          ? config.allCategory.map(c => ({ key: c.key, cn_text: c.cn_text, adminOnly: !!c.adminOnly })) : null,
        commmentPerPage: config.commmentPerPage ?? null,
      },
    };
  }

  function parsePost(html, expectedPostId) {
    const cfg = decodeConfig(html);
    const p = cfg?.postData;
    if (!p || !Array.isArray(p.comments) || !p.op) fail('STRUCTURE');
    if (expectedPostId && p.postId !== expectedPostId) fail('STRUCTURE');
    const doc = new DOMParser().parseFromString(html, 'text/html');
    const byId = new Map();
    const polls = findPolls(doc);
    doc.querySelectorAll('.content-item[data-comment-id]').forEach(el => {
      const art = el.querySelector('article.post-content');
      if (art) byId.set(num(el.getAttribute('data-comment-id')), sanitize(art, polls));
    });
    const comments = p.comments.map(c => {
      const body = byId.get(c.commentId);
      if (body === undefined && !c.blocked) fail('STRUCTURE');
      return {
        commentId: c.commentId, floor: c.floorIndex, pinned: !!c.pined, hot: !!c.hot,
        poster: { uid: c.poster.uid, name: c.poster.name, avatar: c.poster.avatar || `/avatar/${c.poster.uid}.png`,
                  isOp: !!c.poster.isOp, isMe: !!c.poster.isMe },
        createdISO: c.time?.createdDate || null, createdText: c.time?.createdDateRel || '',
        markdown: c.markdown || '', html: body ?? '',
        upvotes: c.upvoteCount || 0, likes: c.likeCount || 0, blocked: !!c.blocked,
        upvoted: !!c.upvoted, liked: !!c.liked,
      };
    });
    return {
      postId: p.postId, title: p.title, category: p.category ?? null, categoryWord: p.categoryWord ?? null,
      page: p.postPage || 1, pageCount: Math.max(1, p.postPageCount || 1), perPage: cfg.commmentPerPage || 10,
      views: num(p.views), locked: !!p.locked, op: { uid: p.op.uid, name: p.op.name },
      collected: !!p.collected, collectionCount: num(p.collectionCount),
      comments, user: normalizeUser(cfg.user),
    };
  }

  // 站点投票接口（官网 vote.js 的请求封装）要 x-dynamic-sign：
  // SHA-1(method \n\n 完整 URL \n\n navigator.userAgent \n\n 请求正文) 的十六进制。在页面里算，跟实际发出的一致。
  // App 端用空值的 x-dynamic-sign 头表示「这个请求要签名」
  const SIGN_HEADER = 'x-dynamic-sign';
  async function dynamicSign(method, url, bodyText) {
    const text = [method.toUpperCase(), new URL(url, location.href).href, navigator.userAgent || '', bodyText ?? ''].join('\n\n');
    const digest = await crypto.subtle.digest('SHA-1', new TextEncoder().encode(text));
    return Array.from(new Uint8Array(digest), b => b.toString(16).padStart(2, '0')).join('');
  }

  // R8：每个请求一个 id，可单独 abort
  const inflight = new Map();
  const REQUEST_TIMEOUT_MS = 20000;
  async function request(id, path, method = 'GET', bodyText = null, headers = {}) {
    const url = safeURL(path);
    const ctl = new AbortController();
    inflight.set(id, ctl);
    const timer = setTimeout(() => ctl.abort(), REQUEST_TIMEOUT_MS);
    try {
      // mode same-origin：跨源跳转在发出目标请求前失败；POST 不允许任何跳转
      const opts = { method, mode: 'same-origin', credentials: 'same-origin', cache: 'no-store',
        headers: { Accept: 'application/json, text/html;q=0.9', ...headers },
        redirect: method === 'GET' ? 'follow' : 'error', signal: ctl.signal };
      if (bodyText != null) { opts.body = bodyText; opts.headers['Content-Type'] = 'application/json'; }
      if (SIGN_HEADER in opts.headers) opts.headers[SIGN_HEADER] = await dynamicSign(method, url, bodyText);
      const res = await fetch(url, opts);
      if (new URL(res.url).origin !== ORIGIN) fail('BAD_PATH');
      const text = await res.text();
      const isJSON = (res.headers.get('Content-Type') || '').includes('application/json');
      // 判定顺序参照 NS Connect ChallengeDetector：可用页面优先，不凭 Server: cloudflare 判断
      const usable = isJSON || /id="nsk-body"|class="post-list"|class="post-content"|id="temp-script"/.test(text);
      const challenge = !usable && (res.headers.get('cf-mitigated') === 'challenge' ||
        /cf-chl|challenge-platform|Just a moment/i.test(text));
      return { status: res.status, retryAfter: res.headers.get('Retry-After'), challenge,
        loginRequired: !isJSON && text.includes('需要注册用户才能查看'), text };
    } finally {
      clearTimeout(timer);
      inflight.delete(id);
    }
  }

  // 合作商家 /providers、友站 /friends：返回 {name, href, uid}。图片有防盗链，站外加载不了，不取
  const LINK_PAGES = {
    providers: { root: '.nsk-providers', links: '.nsk-providers .provider a' },
    friends: { root: '.nsk-friends', links: '.nsk-friends .friends-container a' },
  };
  function parseLinks(html, kind) {
    const page = LINK_PAGES[kind];
    if (!page) fail('BAD_PATH');
    const doc = new DOMParser().parseFromString(html, 'text/html');
    if (!doc.querySelector(page.root)) fail('STRUCTURE');
    const out = [];
    doc.querySelectorAll(page.links).forEach(a => {
      const href = (a.getAttribute('href') || '').trim();
      const uid = /^\/space\/(\d+)/.exec(href)?.[1];
      const name = (a.querySelector('p')?.textContent || a.getAttribute('title') || '').trim();
      if (href && name) out.push({ name, href, uid: uid ? num(uid) : null });
    });
    return out;
  }

  // 验证流程里判断当前顶层页面是否已是正常站点页面
  const isNormalPage = () => !!document.querySelector('#nsk-body, ul.post-list, article.post-content');

  globalThis.NodeDesk = {
    safeURL, request, parseFeed, parsePost, parseLinks, isNormalPage,
    abort: (id) => { inflight.get(id)?.abort(); },
    abortAll: () => { inflight.forEach(c => c.abort()); inflight.clear(); },
    sanitizeHTML: (html) => sanitize(new DOMParser().parseFromString(html, 'text/html').body),
  };
})();
