const fs = require('node:fs');
const words = JSON.parse(fs.readFileSync(0, 'utf8'));
const segmenter = new Intl.Segmenter(undefined, { granularity: 'grapheme' });
process.stdout.write(JSON.stringify(Object.fromEntries(words.map(word => [
  word, [...segmenter.segment(word)].map(({ segment, index }) => ({
    text: segment, utf16: [index, index + segment.length],
  })),
]))));
