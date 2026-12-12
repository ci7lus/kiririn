const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const messages = [];
const window = { postMessage(message) { messages.push(message); } };
vm.runInNewContext(fs.readFileSync(path.join(__dirname, '../dist/html5.js'), 'utf8'), {
    window, location: { origin: 'kiririn-mmt://test' }, URL, TextEncoder, TextDecoder,
});
window.kiririnHTML5.receive({ event: 'program-info', value: {
    name: '現在の番組', start_time: 1000, duration: 60000,
    f_name: '次の番組', f_start_time: 61000, f_duration: 120000,
} });
const info = messages.pop().value;
assert.equal(Object.prototype.toString.call(info.start_time), '[object Date]');
assert.equal(Object.prototype.toString.call(info.f_start_time), '[object Date]');
assert.equal(info.start_time.getTime(), 1000);
assert.equal(info.f_start_time.getTime(), 61000);
assert.equal(info.duration, 60000);
assert.equal(info.f_duration, 120000);
window.kiririnHTML5.receive({ event: 'program-info', value: { name: '現在のみ' } });
assert.equal(messages.pop().value.f_start_time, undefined);
console.log('HTML5 current/following program date bridge passed');
