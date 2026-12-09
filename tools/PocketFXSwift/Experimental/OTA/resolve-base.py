#!/usr/bin/env python3
"""Locate the exact 0.3.12 bundle without trusting its filename or redistributing it."""
import hashlib,json,os,pathlib,sys
M=json.loads(pathlib.Path(__file__).with_name('base-manifest.json').read_text())
def digest(p):
    with p.open('rb') as f:
        h=hashlib.sha256()
        for b in iter(lambda:f.read(1024*1024),b''): h.update(b)
    return h.hexdigest()
def valid(p):
    if p.is_symlink(): return False
    try:
        if p.is_file():return p.stat().st_size==M['zip_bytes'] and digest(p)==M['zip_sha256']
        if not p.is_dir() or p.suffix.lower()!='.app':return False
        for name,info in M['files'].items():
            f=p/name
            if f.is_symlink() or not f.is_file() or f.stat().st_size!=info['bytes'] or digest(f)!=info['sha256']: return False
            if any(parent.is_symlink() for parent in f.parents if parent!=p and p in parent.parents): return False
        # No unreviewed executables/resources: Finder metadata only.
        actual=set()
        for f in p.rglob('*'):
            if f.is_symlink():return False
            if f.is_file() and f.name!='.DS_Store':actual.add(str(f.relative_to(p)))
        return actual==set(M['files'])
    except OSError:return False
def candidates(root):
    for directory,dirs,files in os.walk(root,followlinks=False):
        d=pathlib.Path(directory); depth=len(d.relative_to(root).parts)
        for n in list(dirs):
            if n.lower().endswith('.app'):
                yield d/n;dirs.remove(n)
        for n in files:
            if n.lower().endswith('.zip'):yield d/n
        if depth>=2:dirs[:]=[]
def main():
    requested=pathlib.Path(sys.argv[1]).expanduser() if len(sys.argv)>1 and sys.argv[1] else None
    if requested and requested.exists():
        if valid(requested):print(requested.resolve());return
        sys.exit('The supplied file exists, but does not match the reviewed 0.3.12 ZIP or bundle. No build started.')
    if requested:print(f'Not found: {requested}. Looking for the exact original instead.',file=sys.stderr)
    for root in [pathlib.Path.home()/'Downloads',pathlib.Path('/Applications'),pathlib.Path.home()/'Applications',pathlib.Path.home()/'Desktop']:
        if root.is_dir():
            for p in candidates(root):
                if valid(p):print(p.resolve());return
    sys.exit('Could not locate the exact 0.3.12 ZIP or application. Drag the original ZIP or .app from Finder into Terminal as argument one, followed by the source folder. The filename need not match.')
if __name__=='__main__':main()
