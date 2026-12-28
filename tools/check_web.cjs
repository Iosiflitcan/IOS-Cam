const fs = require('node:fs');
const vm = require('node:vm');
for (const file of ['control.html', 'screen.html']) {
  const html = fs.readFileSync('IOSCamera/Web/' + file, 'utf8');
  for (const match of html.matchAll(/<script(?:\s[^>]*)?>([\s\S]*?)<\/script>/g)) {
    if (match[1].trim()) new vm.Script(match[1], { filename: file });
  }
  console.log(file + ' syntax OK');
}
new vm.Script(fs.readFileSync('IOSCamera/Web/player.js', 'utf8'), { filename: 'player.js' });
