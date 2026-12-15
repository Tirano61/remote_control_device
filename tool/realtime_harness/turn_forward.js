/*
 * Carries TURN traffic, untouched, from an address the tablet can reach to a
 * coturn it cannot (Prompt 49): coturn runs in a temporary WSL distro, whose
 * network only this machine sees.
 *
 *   tablet --UDP/TCP--> BIND_HOST:3478 (this) --> TURN_HOST:3478 (coturn)
 *
 * Only the client side of TURN goes through here. The relayed addresses stay on
 * coturn, so a connection that works through this can only be a relayed one.
 * It opens nothing to the internet, reads nothing of what it carries and logs
 * counts only: `GET 127.0.0.1:CTL_PORT/` answers the bytes of each transport in
 * each direction since it started.
 *
 * Env: BIND_HOST (the LAN address of this machine), TURN_HOST, TURN_PORT (3478),
 * CTL_PORT (3013).
 */
'use strict';

const dgram = require('dgram');
const http = require('http');
const net = require('net');

const BIND_HOST = process.env.BIND_HOST;
const TURN_HOST = process.env.TURN_HOST;
const PORT = Number(process.env.TURN_PORT ?? 3478);
const CTL_PORT = Number(process.env.CTL_PORT ?? 3013);

const count = {
  udp: { clients: 0, up: 0, down: 0 },
  tcp: { clients: 0, up: 0, down: 0 },
};

// --------------------------------------------------------------------- UDP

const front = dgram.createSocket('udp4');
const clients = new Map(); // "address:port" of the client -> its own socket

front.on('message', (message, client) => {
  const key = `${client.address}:${client.port}`;
  let back = clients.get(key);
  if (!back) {
    back = dgram.createSocket('udp4');
    clients.set(key, back);
    count.udp.clients++;
    back.on('message', (answer) => {
      count.udp.down += answer.length;
      front.send(answer, client.port, client.address);
    });
    back.on('error', () => {});
  }
  count.udp.up += message.length;
  back.send(message, PORT, TURN_HOST);
});
front.on('error', (error) => console.log(JSON.stringify({ ev: 'udp', error: error.code })));
front.bind(PORT, BIND_HOST);

// --------------------------------------------------------------------- TCP

net
  .createServer((client) => {
    count.tcp.clients++;
    const back = net.connect(PORT, TURN_HOST);
    client.setNoDelay(true);
    back.setNoDelay(true);
    client.on('data', (data) => (count.tcp.up += data.length));
    back.on('data', (data) => (count.tcp.down += data.length));
    client.pipe(back);
    back.pipe(client);
    const end = () => {
      client.destroy();
      back.destroy();
    };
    for (const socket of [client, back]) {
      socket.on('error', end);
      socket.on('close', end);
    }
  })
  .listen(PORT, BIND_HOST);

http
  .createServer((_, res) => {
    res.writeHead(200, { 'content-type': 'application/json' });
    res.end(JSON.stringify(count));
  })
  .listen(CTL_PORT, '127.0.0.1', () =>
    console.log(JSON.stringify({ ev: 'listening', port: PORT, ctl: CTL_PORT, pid: process.pid })),
  );
