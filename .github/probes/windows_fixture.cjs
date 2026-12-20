// Loaded only in the disposable Windows probe via NODE_OPTIONS.
const fs = require('node:fs');
const path = require('node:path');
const events = path.join(__dirname, 'events');
if (!process.env.UPDATE_PROFILE) {
  fs.appendFileSync(events, 'unexpected prerequisite execution');
  process.exit(1);
}
const draft = path.join(process.env.UPDATE_PROFILE, 'draft');
const version = fs.readFileSync(path.join(path.dirname(process.execPath), 'version.txt'), 'utf8');
fs.appendFileSync(events, version);
const data = fs.readFileSync(draft, 'utf8');
if (version === '3') {
  if (data === 'edited') fs.writeFileSync(draft, 'failed');
  process.exit(17);
}
if (version === '1' && data !== 'saved') process.exit(18);
if (version === '2') {
  if (!['saved', 'edited'].includes(data)) process.exit(19);
  fs.writeFileSync(draft, 'edited');
}
fs.writeSync(1, 'UPDATE_READY ' + process.env.UPDATE_TRIAL + '\n');
process.exit(0);
