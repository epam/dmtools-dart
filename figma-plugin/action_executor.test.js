const test = require('node:test');
const assert = require('node:assert/strict');
const {executeActions} = require('./code.js');

function makeNode(id, type = 'RECTANGLE') {
  return {
    id,
    type,
    name: id,
    x: 0,
    y: 0,
    width: 10,
    height: 10,
    opacity: 1,
    fills: [],
    strokes: [],
    resize(width, height) {
      this.width = width;
      this.height = height;
    },
    remove() {
      this.removed = true;
    },
  };
}

function fakeFigma() {
  const node = makeNode('1:2');
  return {
    root: {name: 'Design'},
    currentPage: {selection: [node]},
    getNodeByIdAsync: async (id) => id === node.id ? node : null,
    loadFontAsync: async () => {},
    ungroup: () => [],
    variables: {},
    node,
  };
}

test('rejects a file-name mismatch before applying edits', async () => {
  const figma = fakeFigma();
  const result = await executeActions(figma, {
    expectedFileName: 'Another design',
    actions: [{type: 'delete_node', nodeId: '1:2'}],
  });
  assert.equal(result.success, false);
  assert.equal(figma.node.removed, undefined);
});

test('updates node appearance and dimensions', async () => {
  const figma = fakeFigma();
  const result = await executeActions(figma, {
    expectedFileName: 'Design',
    actions: [{
      type: 'update_node',
      nodeId: '1:2',
      properties: {
        fills: '#6750A4',
        opacity: 0.8,
        width: 120,
        height: 44,
      },
    }],
  });
  assert.equal(result.success, true);
  assert.equal(figma.node.width, 120);
  assert.equal(figma.node.height, 44);
  assert.equal(figma.node.opacity, 0.8);
  assert.deepEqual(figma.node.fills[0].color, {
    r: 0x67 / 255,
    g: 0x50 / 255,
    b: 0xa4 / 255,
  });
});

test('moves a node without changing its parent by default', async () => {
  const figma = fakeFigma();
  const parent = {appendChild() {}};
  figma.node.parent = parent;
  const result = await executeActions(figma, {
    expectedFileName: 'Design',
    actions: [{
      type: 'move_node',
      nodeId: '1:2',
      x: 25,
      y: 40,
    }],
  });
  assert.equal(result.success, true);
  assert.equal(figma.node.parent, parent);
  assert.equal(figma.node.x, 25);
  assert.equal(figma.node.y, 40);
});

test('loads the text node font when updating an empty text node', async () => {
  const figma = fakeFigma();
  const fontName = {family: 'Inter', style: 'Regular'};
  const textNode = makeNode('1:3', 'TEXT');
  textNode.characters = '';
  textNode.fontName = fontName;
  textNode.getRangeAllFontNames = () => [];
  const loadedFonts = [];
  figma.getNodeByIdAsync = async (id) => id === textNode.id ? textNode : null;
  figma.loadFontAsync = async (font) => loadedFonts.push(font);

  const result = await executeActions(figma, {
    expectedFileName: 'Design',
    actions: [{
      type: 'update_node',
      nodeId: textNode.id,
      properties: {characters: 'Hello'},
    }],
  });
  assert.equal(result.success, true);
  assert.deepEqual(loadedFonts, [fontName]);
});

test('loads the font before changing text alignment', async () => {
  const figma = fakeFigma();
  const fontName = {family: 'Inter', style: 'Bold'};
  const textNode = makeNode('1:4', 'TEXT');
  textNode.characters = 'Label';
  textNode.fontName = fontName;
  textNode.getRangeAllFontNames = () => [fontName];
  const loadedFonts = [];
  figma.getNodeByIdAsync = async (id) => id === textNode.id ? textNode : null;
  figma.loadFontAsync = async (font) => loadedFonts.push(font);

  const result = await executeActions(figma, {
    expectedFileName: 'Design',
    actions: [{
      type: 'update_node',
      nodeId: textNode.id,
      properties: {textAlignVertical: 'CENTER', height: 56},
    }],
  });
  assert.equal(result.success, true);
  assert.deepEqual(loadedFonts, [fontName]);
  assert.equal(textNode.textAlignVertical, 'CENTER');
});

test('stops a batch on invalid properties and reports partial results', async () => {
  const figma = fakeFigma();
  const result = await executeActions(figma, {
    expectedFileName: 'Design',
    actions: [
      {type: 'get_selection'},
      {
        type: 'update_node',
        nodeId: '1:2',
        properties: {unknownProperty: true},
      },
      {type: 'delete_node', nodeId: '1:2'},
    ],
  });
  assert.equal(result.success, false);
  assert.equal(result.failedIndex, 1);
  assert.equal(result.results.length, 1);
  assert.equal(figma.node.removed, undefined);
});

test('exports a node as a base64 image', async () => {
  const figma = fakeFigma();
  const bytes = Uint8Array.from([1, 2, 3]);
  const calls = [];
  figma.base64Encode = (data) => Buffer.from(data).toString('base64');
  figma.node.exportAsync = async (settings) => {
    calls.push(settings);
    return bytes;
  };
  const result = await executeActions(figma, {
    expectedFileName: 'Design',
    actions: [{type: 'export_node', nodeId: '1:2', format: 'jpg', scale: 2}],
  });
  assert.equal(result.success, true);
  assert.deepEqual(calls, [{format: 'JPG', constraint: {type: 'SCALE', value: 2}}]);
  assert.deepEqual(result.results[0], {
    id: '1:2', name: '1:2', type: 'RECTANGLE', x: 0, y: 0, width: 10, height: 10,
    format: 'JPG', scale: 2, bytes: 3, base64: 'AQID',
  });
});

test('export_node rejects unsupported formats, scales and oversized images', async () => {
  const figma = fakeFigma();
  figma.base64Encode = (data) => 'A'.repeat(data.length);
  figma.node.exportAsync = async () => new Uint8Array(1500001);
  const run = (action) => executeActions(figma, {
    expectedFileName: 'Design',
    actions: [{type: 'export_node', nodeId: '1:2', ...action}],
  });
  assert.match((await run({format: 'SVG'})).error, /format must be PNG or JPG/);
  assert.match((await run({scale: 5})).error, /scale must be a number/);
  assert.match((await run({})).error, /too large/);
});

test('export_node rejects a batch whose images together exceed the bridge limit', async () => {
  const figma = fakeFigma();
  figma.base64Encode = (data) => 'A'.repeat(data.length);
  figma.node.exportAsync = async () => new Uint8Array(1000000);
  const result = await executeActions(figma, {
    expectedFileName: 'Design',
    actions: [
      {type: 'export_node', nodeId: '1:2'},
      {type: 'export_node', nodeId: '1:2'},
    ],
  });
  assert.equal(result.success, false);
  assert.equal(result.failedIndex, 1);
  assert.match(result.error, /of one batch are too large/);
  assert.equal(result.results.length, 1);
});
