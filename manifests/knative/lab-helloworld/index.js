const express = require('express');
const os = require('os');

const app = express();
const port = process.env.PORT || 8080;

app.get('/', (req, res) => {
  const name = process.env.NAME || 'World';
  const revision = process.env.K_REVISION || 'local';
  res.send(`Hello ${name}! (revision: ${revision}, pod: ${os.hostname()})\n`);
});

app.get('/healthz', (req, res) => {
  res.status(200).json({ status: 'ok' });
});

app.listen(port, () => {
  console.log(`helloworld: listening on port ${port}`);
});
