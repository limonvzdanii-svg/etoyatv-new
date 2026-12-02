'use strict';

const path = require('path');

// MEDIA_STORAGE_PATH is an absolute container path in Docker (/public), or a
// path relative to the project working directory for a local development run.
const configuredRoot = String(process.env.MEDIA_STORAGE_PATH || '').trim();
const MEDIA_ROOT = path.resolve(
  configuredRoot || path.join(__dirname, '..', 'public')
);

module.exports = { MEDIA_ROOT };
