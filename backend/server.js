// Backend API skeleton. Railway provides PORT; DATABASE_URL points to the Neon database.
// Today the frontend talks to Neon Auth / Data API directly; server-side logic goes here.
const http = require('http');

const json = (res, code, body) => {
  res.writeHead(code, { 'Content-Type': 'application/json; charset=utf-8', 'Access-Control-Allow-Origin': process.env.FRONTEND_ORIGIN || '*' });
  res.end(JSON.stringify(body));
};

http.createServer((req, res) => {
  const { pathname } = new URL(req.url, 'http://x');
  if (pathname === '/health') return json(res, 200, { status: 'ok' });
  if (pathname === '/api/info') return json(res, 200, { service: 'backend', env: process.env.RAILWAY_ENVIRONMENT_NAME || 'local', databaseConfigured: Boolean(process.env.DATABASE_URL) });
  json(res, 404, { error: 'not found' });
}).listen(process.env.PORT || 3000, () => console.log('backend listening'));
