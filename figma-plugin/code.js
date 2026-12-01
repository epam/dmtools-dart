function findNode(figmaApi, id) {
  return figmaApi.getNodeByIdAsync(id).then((node) => {
    if (!node) throw new Error(`Node not found: ${id}`);
    return node;
  });
}

function colorPaint(value) {
  if (typeof value !== 'string') return value;
  const hex = value.replace(/^#/, '');
  if (!/^[0-9a-f]{6}$/i.test(hex)) {
    throw new Error(`Expected a six-digit hex color, got ${value}`);
  }
  return {
    type: 'SOLID',
    color: {
      r: parseInt(hex.slice(0, 2), 16) / 255,
      g: parseInt(hex.slice(2, 4), 16) / 255,
      b: parseInt(hex.slice(4, 6), 16) / 255,
    },
  };
}

function normalizePaints(value) {
  if (typeof value === 'string') return [colorPaint(value)];
  if (!Array.isArray(value)) throw new Error('fills/strokes must be a color or paint array');
  return value.map((paint) => ({...paint}));
}

async function loadTextFonts(figmaApi, node, properties) {
  if (node.type !== 'TEXT') return;
  const needsFont = [
    'characters', 'fontName', 'fontSize', 'lineHeight', 'letterSpacing',
    'textAlignHorizontal', 'textAlignVertical', 'textAutoResize',
  ].some((key) => Object.hasOwn(properties, key));
  if (!needsFont) return;
  const fonts = node.getRangeAllFontNames(0, node.characters.length);
  if (fonts.length === 0 && node.fontName !== figmaApi.mixed) {
    fonts.push(node.fontName);
  }
  await Promise.all(fonts.map((font) => figmaApi.loadFontAsync(font)));
  if (properties.fontName) await figmaApi.loadFontAsync(properties.fontName);
}

const editableProperties = new Set([
  'name', 'x', 'y', 'width', 'height', 'rotation', 'opacity', 'visible', 'locked',
  'fills', 'strokes', 'strokeWeight', 'cornerRadius',
  'layoutMode', 'primaryAxisSizingMode', 'counterAxisSizingMode',
  'primaryAxisAlignItems', 'counterAxisAlignItems', 'itemSpacing',
  'paddingLeft', 'paddingRight', 'paddingTop', 'paddingBottom',
  'layoutWrap', 'counterAxisSpacing', 'clipsContent',
  'layoutSizingHorizontal', 'layoutSizingVertical', 'layoutPositioning',
  'characters', 'fontName', 'fontSize', 'lineHeight', 'letterSpacing',
  'textAlignHorizontal', 'textAlignVertical', 'textAutoResize',
]);

async function updateNode(figmaApi, node, properties) {
  if (!properties || typeof properties !== 'object' || Array.isArray(properties)) {
    throw new Error('properties must be an object');
  }
  const unknown = Object.keys(properties).filter((key) => !editableProperties.has(key));
  if (unknown.length) throw new Error(`Unsupported node properties: ${unknown.join(', ')}`);
  await loadTextFonts(figmaApi, node, properties);
  for (const [key, value] of Object.entries(properties)) {
    if (key === 'width' || key === 'height') continue;
    if (key === 'fills' || key === 'strokes') {
      node[key] = normalizePaints(value);
    } else {
      node[key] = value;
    }
  }
  if (Object.hasOwn(properties, 'width') || Object.hasOwn(properties, 'height')) {
    node.resize(properties.width ?? node.width, properties.height ?? node.height);
  }
  return inspectNode(node);
}

async function getParent(figmaApi, parentId) {
  if (!parentId) return figmaApi.currentPage;
  const parent = await findNode(figmaApi, parentId);
  if (!('appendChild' in parent)) throw new Error(`Node cannot contain children: ${parentId}`);
  return parent;
}

async function createNode(figmaApi, action) {
  const kind = action.nodeType;
  let node;
  if (kind === 'frame') node = figmaApi.createFrame();
  else if (kind === 'rectangle') node = figmaApi.createRectangle();
  else if (kind === 'ellipse') node = figmaApi.createEllipse();
  else if (kind === 'text') {
    node = figmaApi.createText();
    const fontName = action.properties?.fontName ?? {family: 'Inter', style: 'Regular'};
    await figmaApi.loadFontAsync(fontName);
    node.fontName = fontName;
    if (typeof action.properties?.characters === 'string') {
      node.characters = action.properties.characters;
    }
  } else {
    throw new Error(`Unsupported nodeType: ${kind}`);
  }
  const parent = await getParent(figmaApi, action.parentId);
  parent.appendChild(node);
  if (action.properties) await updateNode(figmaApi, node, action.properties);
  return inspectNode(node);
}

async function nodeAction(figmaApi, action) {
  const node = await findNode(figmaApi, action.nodeId);
  switch (action.type) {
    case 'update_node':
      return updateNode(figmaApi, node, action.properties);
    case 'delete_node':
      node.remove();
      return {id: action.nodeId, deleted: true};
    case 'clone_node': {
      const clone = node.clone();
      if (action.name) clone.name = action.name;
      if (typeof action.x === 'number') clone.x = action.x;
      if (typeof action.y === 'number') clone.y = action.y;
      return inspectNode(clone);
    }
    case 'move_node': {
      const parent = action.parentId
        ? await getParent(figmaApi, action.parentId)
        : node.parent;
      if (!parent || !('appendChild' in parent)) {
        throw new Error('Node has no editable parent');
      }
      if (node.parent !== parent) parent.appendChild(node);
      if (typeof action.index === 'number') {
        parent.insertChild(action.index, node);
      }
      if (typeof action.x === 'number') node.x = action.x;
      if (typeof action.y === 'number') node.y = action.y;
      return inspectNode(node);
    }
    case 'reorder_node': {
      if (!node.parent || !('insertChild' in node.parent)) {
        throw new Error('Node has no reorderable parent');
      }
      node.parent.insertChild(action.index, node);
      return inspectNode(node);
    }
    case 'ungroup_node': {
      const children = figmaApi.ungroup(node);
      return children.map(inspectNode);
    }
    case 'create_component':
      return inspectNode(figmaApi.createComponentFromNode(node));
    case 'create_instance':
      return createInstance(figmaApi, node, action);
    case 'detach_instance':
      return inspectNode(node.detachInstance());
    case 'get_component_properties':
      return node.componentProperties ?? {};
    case 'update_component_properties':
      node.setProperties(action.properties);
      return node.componentProperties;
    case 'delete_page':
      if (node.type !== 'PAGE') throw new Error('delete_page requires a page node');
      if (figmaApi.root.children.length <= 1) throw new Error('Cannot delete the last page');
      node.remove();
      return {id: action.nodeId, deleted: true};
    case 'rename_page':
      if (node.type !== 'PAGE') throw new Error('rename_page requires a page node');
      node.name = action.name;
      return inspectNode(node);
    case 'export_node':
      return exportNode(figmaApi, node, action);
    default:
      throw new Error(`Unsupported node action: ${action.type}`);
  }
}

const exportFormats = new Set(['PNG', 'JPG']);
// The bridge accepts plugin results up to 2 MiB; keep the base64 payload of a
// whole batch (not just one image) below that.
const maxExportBase64Length = 1500000;

async function exportNode(figmaApi, node, action) {
  if (typeof node.exportAsync !== 'function') {
    throw new Error(`Node cannot be exported: ${action.nodeId}`);
  }
  const format = String(action.format ?? 'PNG').toUpperCase();
  if (!exportFormats.has(format)) throw new Error('format must be PNG or JPG');
  const scale = action.scale ?? 1;
  if (typeof scale !== 'number' || !(scale >= 0.01 && scale <= 4)) {
    throw new Error('scale must be a number between 0.01 and 4');
  }
  const bytes = await node.exportAsync({format, constraint: {type: 'SCALE', value: scale}});
  const base64 = figmaApi.base64Encode(bytes);
  if (base64.length > maxExportBase64Length) {
    throw new Error(`Exported image is too large (${bytes.length} bytes); lower the scale`);
  }
  return {...inspectNode(node), format, scale, bytes: bytes.length, base64};
}

async function createInstance(figmaApi, component, action) {
  if (component.type !== 'COMPONENT') throw new Error('componentId must identify a component');
  const instance = component.createInstance();
  const parent = await getParent(figmaApi, action.parentId);
  parent.appendChild(instance);
  if (typeof action.x === 'number') instance.x = action.x;
  if (typeof action.y === 'number') instance.y = action.y;
  return inspectNode(instance);
}

async function createAction(figmaApi, action) {
  switch (action.type) {
    case 'create_node':
      return createNode(figmaApi, action);
    case 'create_page': {
      const page = figmaApi.createPage();
      if (action.name) page.name = action.name;
      return inspectNode(page);
    }
    case 'create_section': {
      const section = figmaApi.createSection();
      section.name = action.name ?? 'Section';
      const parent = await getParent(figmaApi, action.parentId);
      parent.appendChild(section);
      if (typeof action.x === 'number') section.x = action.x;
      if (typeof action.y === 'number') section.y = action.y;
      if (typeof action.width === 'number' && typeof action.height === 'number') {
        section.resize(action.width, action.height);
      }
      return inspectNode(section);
    }
    case 'group_nodes': {
      if (!Array.isArray(action.nodeIds) || action.nodeIds.length < 2) {
        throw new Error('group_nodes requires at least two nodeIds');
      }
      const nodes = await Promise.all(action.nodeIds.map((id) => findNode(figmaApi, id)));
      const parent = nodes[0].parent;
      if (nodes.some((node) => node.parent !== parent)) {
        throw new Error('All grouped nodes must have the same parent');
      }
      const group = figmaApi.group(nodes, parent);
      if (action.name) group.name = action.name;
      return inspectNode(group);
    }
    case 'create_component_set': {
      if (!Array.isArray(action.nodeIds) || action.nodeIds.length < 2) {
        throw new Error('create_component_set requires at least two components');
      }
      const nodes = await Promise.all(action.nodeIds.map((id) => findNode(figmaApi, id)));
      if (nodes.some((node) => node.type !== 'COMPONENT')) {
        throw new Error('Every node in a component set must be a component');
      }
      return inspectNode(figmaApi.combineAsVariants(nodes, nodes[0].parent));
    }
    case 'create_variable_collection': {
      const collection = figmaApi.variables.createVariableCollection(action.name);
      return {id: collection.id, name: collection.name, defaultModeId: collection.defaultModeId};
    }
    case 'create_variable': {
      const collection = figmaApi.variables.getVariableCollectionById(action.collectionId);
      if (!collection) throw new Error(`Collection not found: ${action.collectionId}`);
      const variable = figmaApi.variables.createVariable(
        action.name,
        collection,
        action.resolvedType,
      );
      if (Object.hasOwn(action, 'value')) {
        variable.setValueForMode(action.modeId ?? collection.defaultModeId, action.value);
      }
      return {id: variable.id, name: variable.name, resolvedType: variable.resolvedType};
    }
    case 'import_svg': {
      if (typeof action.svg !== 'string' || !action.svg.trim()) {
        throw new Error('svg must be a non-empty string');
      }
      const vector = figmaApi.createNodeFromSvg(action.svg);
      const parent = await getParent(figmaApi, action.parentId);
      parent.appendChild(vector);
      if (typeof action.x === 'number') vector.x = action.x;
      if (typeof action.y === 'number') vector.y = action.y;
      return inspectNode(vector);
    }
    case 'create_image':
      return createImage(figmaApi, action);
    default:
      throw new Error(`Unsupported create action: ${action.type}`);
  }
}

function createImage(figmaApi, action) {
  if (typeof action.base64 !== 'string') throw new Error('base64 image data is required');
  const bytes = Uint8Array.from(atob(action.base64), (char) => char.charCodeAt(0));
  const image = figmaApi.createImage(bytes);
  const node = figmaApi.createRectangle();
  node.name = action.name ?? 'Image';
  node.fills = [{type: 'IMAGE', imageHash: image.hash, scaleMode: 'FILL'}];
  if (typeof action.width === 'number' && typeof action.height === 'number') {
    node.resize(action.width, action.height);
  }
  return getParent(figmaApi, action.parentId).then((parent) => {
    parent.appendChild(node);
    if (typeof action.x === 'number') node.x = action.x;
    if (typeof action.y === 'number') node.y = action.y;
    return inspectNode(node);
  });
}

async function runAction(figmaApi, action) {
  if (!action || typeof action !== 'object' || typeof action.type !== 'string') {
    throw new Error('Every action needs a string type');
  }
  if (action.type === 'get_selection') {
    return figmaApi.currentPage.selection.map(inspectNode);
  }
  const createActionTypes = new Set([
    'create_node', 'create_page', 'create_section', 'create_component_set',
    'create_variable_collection', 'create_variable', 'create_image', 'import_svg',
    'group_nodes',
  ]);
  if (createActionTypes.has(action.type)) {
    return createAction(figmaApi, action);
  }
  if (action.type === 'delete_variable') {
    const variable = figmaApi.variables.getVariableById(action.variableId);
    if (!variable) throw new Error(`Variable not found: ${action.variableId}`);
    variable.remove();
    return {id: action.variableId, deleted: true};
  }
  if (action.type === 'set_variable_value') {
    const variable = figmaApi.variables.getVariableById(action.variableId);
    if (!variable) throw new Error(`Variable not found: ${action.variableId}`);
    const collection = figmaApi.variables.getVariableCollectionById(
      variable.variableCollectionId,
    );
    if (!collection) throw new Error('Variable collection not found');
    const modeId = action.modeId ?? collection.defaultModeId;
    variable.setValueForMode(modeId, action.value);
    return {id: variable.id, modeId, value: action.value};
  }
  if (action.type === 'swap_instance') {
    const [instance, component] = await Promise.all([
      findNode(figmaApi, action.nodeId),
      findNode(figmaApi, action.componentId),
    ]);
    if (instance.type !== 'INSTANCE' || component.type !== 'COMPONENT') {
      throw new Error('swap_instance requires an instance and a component');
    }
    instance.swapComponent(component);
    return inspectNode(instance);
  }
  return nodeAction(figmaApi, action);
}

function inspectNode(node) {
  return {
    id: node.id,
    name: node.name,
    type: node.type,
    x: node.x,
    y: node.y,
    width: node.width,
    height: node.height,
  };
}

async function executeActions(figmaApi, command) {
  if (figmaApi.root.name !== command.expectedFileName) {
    return {
      success: false,
      error: `Open file mismatch: expected "${command.expectedFileName}", `
        + `but the active file is "${figmaApi.root.name}"`,
      results: [],
    };
  }
  const results = [];
  let exportedBase64Length = 0;
  for (let index = 0; index < command.actions.length; index += 1) {
    try {
      const result = await runAction(figmaApi, command.actions[index]);
      exportedBase64Length += typeof result?.base64 === 'string' ? result.base64.length : 0;
      if (exportedBase64Length > maxExportBase64Length) {
        throw new Error('Exported images of one batch are too large; export fewer nodes per batch or lower the scale');
      }
      results.push(result);
    } catch (error) {
      return {
        success: false,
        error: `Action ${index} (${command.actions[index]?.type}): ${error.message}`,
        failedIndex: index,
        results,
      };
    }
  }
  return {success: true, results};
}

if (typeof figma !== 'undefined') {
  figma.showUI(__html__, {width: 360, height: 320});
  figma.ui.onmessage = async (message) => {
    if (message?.type !== 'execute') return;
    const outcome = await executeActions(figma, message.command);
    figma.ui.postMessage({
      type: 'completed',
      requestId: message.command.requestId,
      ...outcome,
    });
  };
}

if (typeof module !== 'undefined') {
  module.exports = {executeActions, runAction};
}
