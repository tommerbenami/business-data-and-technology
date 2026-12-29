// Static file server for the frontend. Railway provides PORT.
const http = require('http');
const fs = require('fs');
const path = require('path');

const root = __dirname;
const types = {
  '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8',
  '.css': 'text/css; charset=utf-8', '.svg': 'image/svg+xml', '.png': 'image/png', '.json': 'application/json',
  '.jpg': 'image/jpeg', '.webp': 'image/webp', '.mp4': 'video/mp4',
};

http.createServer((req, res) => {
  let rel = decodeURIComponent(new URL(req.url, 'http://x').pathname);
  if (rel === '/health') { res.writeHead(200); return res.end('ok'); }
  if (rel.endsWith('/')) rel += 'index.html';
  const file = path.normalize(path.join(root, rel));
  if (!file.startsWith(root) || ['server.js', 'package.json', 'railway.json', 'serve.ps1'].includes(path.basename(file))) {
    res.writeHead(404); return res.end('Not found');
  }
  fs.readFile(file, (err, data) => {
    if (err) { res.writeHead(404); return res.end('Not found'); }
    const type = types[path.extname(file)] || 'application/octet-stream';
    // Safari plays a video only from a server that answers requests for a part of the file.
    const part = path.extname(file) === '.mp4' && /^bytes=(\d+)-(\d*)$/.exec(req.headers.range || '');
    if (part) {
      const from = Number(part[1]), to = Math.min(part[2] ? Number(part[2]) : Infinity, data.length - 1);
      if (from > to) { res.writeHead(416, { 'Content-Range': `bytes */${data.length}` }); return res.end(); }
      res.writeHead(206, { 'Content-Type': type, 'Accept-Ranges': 'bytes', 'Content-Range': `bytes ${from}-${to}/${data.length}`, 'Content-Length': to - from + 1 });
      return res.end(data.subarray(from, to + 1));
    }
    res.writeHead(200, { 'Content-Type': type, 'Content-Length': data.length, ...(type === 'video/mp4' && { 'Accept-Ranges': 'bytes' }) });
    res.end(data);
  });
}).listen(process.env.PORT || 5173, () => console.log('frontend listening'));
