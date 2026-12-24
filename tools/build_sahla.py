"""Build the «خدمات السهله» site (folder sahla/) from Al-Hosseini's hosted build.

Same app, same Supabase project, but every database name points at Sahla's own
tables (sahla_docs, sahla_members, sahla_backups, sahla-files bucket), so the two
shops never see each other's data. Run after every change to index.html / sb-shim.js:

    python3 tools/build_sahla.py
"""
import json, os, re, shutil

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, 'sahla')
NAME = 'خدمات السهله'
SHORT = 'السهله'


def rep(s, a, b, count=1):
    n = s.count(a)
    assert n >= count, f'expected {count}x {a[:60]!r}, found {n}'
    return s.replace(a, b)


# ---------- shim: same login + sync code, Sahla's tables ----------
shim = open(os.path.join(ROOT, 'sb-shim.js'), encoding='utf-8').read()
shim = rep(shim, """  const sb = window.supabase.createClient(SB_URL, SB_KEY, { auth: { persistSession: true, autoRefreshToken: true } });
  window.__sb = sb;""", """  const raw = window.supabase.createClient(SB_URL, SB_KEY, { auth: { persistSession: true, autoRefreshToken: true } });
  /* «خدمات السهله»: the same client, but every table / function / bucket name is mapped to Sahla's own */
  const TBL = { docs:'sahla_docs', members:'sahla_members', backups:'sahla_backups' };
  const FN = { make_backup:'sahla_make_backup', restore_backup:'sahla_restore_backup', acquire_lock:'sahla_acquire_lock', release_lock:'sahla_release_lock' };
  const sb = {
    auth: raw.auth,
    from: t => raw.from(TBL[t] || t),
    rpc: (f, a, o) => raw.rpc(FN[f] || f, a, o),
    storage: { from: b => raw.storage.from(b === 'files' ? 'sahla-files' : b) },
    functions: { invoke: (n, o = {}) => raw.functions.invoke(n, { ...o, headers: { ...(o.headers || {}), 'x-tenant': 'sahla' } }) },
    channel: (...a) => raw.channel(...a),
    removeChannel: c => raw.removeChannel(c)
  };
  window.__sb = sb; window.__tenant = 'sahla';""")
shim = rep(shim, "{event:'*',schema:'public',table:'docs'}", "{event:'*',schema:'public',table:'sahla_docs'}")
shim = rep(shim, "sb.channel('docs-all-'+Date.now())", "sb.channel('sahla-docs-'+Date.now())")
shim = rep(shim, "const shop = 'مکتب السید الحسینی';", f"const shop = '{NAME}';")
shim = shim.replace('<img src="/logo.png" alt="الحسینی"', f'<img src="/logo-navy.png" alt="{SHORT}"')
assert 'الحسینی' not in shim.replace('Al-Hosseini', ''), 'brand left in shim'

# ---------- page ----------
html = open(os.path.join(ROOT, 'index.html'), encoding='utf-8').read()
html = rep(html, '<title>مکتب السید الحسینی — حسابداری صرافی</title>', f'<title>{NAME} — حسابداری صرافی</title>')
html = rep(html, '<meta name="theme-color" content="#14202b">', '<meta name="theme-color" content="#0c0e12">')
html = rep(html, '<script src="/sb-shim.js"></script>', '<script src="/sahla-shim.js"></script>')
html = html.replace('alt="الحسینی"', f'alt="{SHORT}"')
html = rep(html, "demoAccessPanel($('#p-admin'));", '')            # demo logins belong to Al-Hosseini only
html = rep(html, '<div class="panel"><h2>تنظیمات <span data-sec="gold">', '<div class="panel" hidden><h2>تنظیمات <span data-sec="gold">')  # gold/fuel/payroll settings: sections not used here
html = rep(html, "id:'alhosseini-backups'", "id:'sahla-backups'")
html = rep(html, '`alhosseini-backup-${BK.stamp(d)}.json`', '`sahla-backup-${BK.stamp(d)}.json`')
# gold accent to match the logo
html = rep(html, '<style>[hidden]{display:none!important}body{margin:0}</style>',
           '<style>[hidden]{display:none!important}body{margin:0}:root{--accent:#b8862a;--accent-soft:#f6ecd6}</style>')

os.makedirs(os.path.join(OUT, 'icons'), exist_ok=True)
open(os.path.join(OUT, 'index.html'), 'w', encoding='utf-8').write(html)
open(os.path.join(OUT, 'sahla-shim.js'), 'w', encoding='utf-8').write(shim)
json.dump({"name": f"{NAME} — حسابداری صرافی", "short_name": SHORT, "lang": "fa", "dir": "rtl", "start_url": "/",
           "display": "standalone", "background_color": "#0c0e12", "theme_color": "#0c0e12",
           "icons": [{"src": "/icons/icon-192.png", "sizes": "192x192", "type": "image/png"},
                     {"src": "/icons/icon-512.png", "sizes": "512x512", "type": "image/png"},
                     {"src": "/icons/maskable-512.png", "sizes": "512x512", "type": "image/png", "purpose": "maskable"}]},
          open(os.path.join(OUT, 'manifest.webmanifest'), 'w', encoding='utf-8'), ensure_ascii=False)
# smart camera page: same page, Sahla's tables
cam_src, cam_out = os.path.join(ROOT, 'camera'), os.path.join(OUT, 'camera')
shutil.rmtree(cam_out, ignore_errors=True); shutil.copytree(cam_src, cam_out)
cam = open(os.path.join(cam_out, 'index.html'), encoding='utf-8').read()
cam = rep(cam, "window.__CAM = { docs:'docs', members:'members' };", "window.__CAM = { docs:'sahla_docs', members:'sahla_members' };")
open(os.path.join(cam_out, 'index.html'), 'w', encoding='utf-8').write(cam)
vj = json.load(open(os.path.join(ROOT, 'vercel.json')))
vj.pop('redirects', None)
vj['redirects'] = [{"source": "/:path*", "has": [{"type": "host", "value": "www.alsahla-ex.com"}],
                    "destination": "https://alsahla-ex.com/:path*", "permanent": True}]
json.dump(vj, open(os.path.join(OUT, 'vercel.json'), 'w'))
print('built', OUT, len(html), 'bytes')
