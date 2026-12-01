import '../../mcp/tool_definition.dart';
import '../../mcp/tool_param.dart';

/// Returns tools backed by the local Figma Plugin API bridge.
List<ToolDefinition> figmaPluginEditingTools() => [
      ToolDefinition(
        name: 'figma_execute_actions',
        description: 'Apply 1–100 ordered edits to the currently open Figma '
            'file through the DMTools development plugin. Requires the plugin '
            'to be connected and expectedFileName to exactly match the open '
            'file. Actions support node creation/update/deletion/movement, '
            'grouping, components, pages, sections, text, images/SVG, '
            'variables, and Auto Layout. export_node renders a node to a '
            'PNG/JPG file (result carries its path) for visual checks. A '
            'failed action stops the batch; previous actions are not rolled '
            'back.',
        integration: 'figma',
        category: 'editing',
        params: [
          ToolParam(
            name: 'expectedFileName',
            description: 'Exact name of the Figma file currently open in the '
                'connected development plugin; helps catch accidental file '
                'mismatches, but file names are not unique identifiers.',
          ),
          ToolParam(
            name: 'actions',
            description: 'Ordered array of action objects. Each action has a '
                'type and operation-specific fields.',
            type: 'array',
            items: {'type': 'object'},
          ),
        ],
      ),
      ToolDefinition(
        name: 'figma_get_selection',
        description: 'Get the current selection from the open Figma file '
            'through the connected DMTools development plugin.',
        integration: 'figma',
        category: 'editing',
        params: [
          ToolParam(
            name: 'expectedFileName',
            description: 'Exact name of the Figma file currently open.',
          ),
        ],
      ),
      ToolDefinition(
        name: 'figma_plugin_status',
        description: 'Check whether the local DMTools bridge and Figma '
            'development plugin are connected.',
        integration: 'figma',
        category: 'system',
        params: [],
      ),
    ];
