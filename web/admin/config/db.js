const mysql = require('mysql2/promise');

const pool = mysql.createPool({
  host: process.env.DB_HOST || 'localhost',
  user: process.env.DB_USER || 'root',
  password: process.env.DB_PASSWORD || '',
  database: process.env.DB_NAME || 'yatv',
  allowPublicKeyRetrieval: /^(1|true|yes)$/i.test(String(process.env.DB_ALLOW_PUBLIC_KEY_RETRIEVAL || '')),
  waitForConnections: true,
  connectionLimit: 10,
  queueLimit: 0,
  charset: 'utf8mb4'
});

module.exports = { pool };
