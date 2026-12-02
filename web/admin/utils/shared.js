'use strict';

const fs = require('fs');
const path = require('path');

const roots = [
  path.resolve(__dirname, '../shared-utils'),
  path.resolve(__dirname, '../../utils')
];

function getSharedUtility(name) {
  if (typeof name !== 'string' || !/^[A-Za-z0-9_-]+$/.test(name)) {
    throw new TypeError('Invalid shared utility name');
  }

  for (const root of roots) {
    const candidate = path.join(root, name + '.js');
    if (fs.existsSync(candidate)) {
      return require(candidate);
    }
  }

  throw new Error(
    'Shared utility "' + name + '" was not found. Checked: ' + roots.join(', ')
  );
}

module.exports = getSharedUtility;
