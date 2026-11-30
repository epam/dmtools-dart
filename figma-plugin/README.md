# DMTools Figma Plugin Bridge

The Figma REST API cannot edit canvas nodes. This development plugin uses the
Figma Plugin API in the currently open Figma Design file and receives edits
from DMTools through an authenticated loopback HTTP bridge.

## Setup

1. Generate a private bridge token, for example with `openssl rand -hex 32`.
   Add it as `FIGMA_PLUGIN_BRIDGE_TOKEN=<token>` to `dmtools.env`. Do not commit
   the token.
2. Start the bridge from the repository root and leave it running:

   ```sh
   dart run bin/dmtools.dart figma-plugin-bridge
   ```

3. In Figma Design, select **Plugins → Development → Import plugin from
   manifest** and choose this folder's `manifest.json`. If Figma asks for a
   development plugin ID, generate one and keep it in your local manifest.
4. Run **DMTools Figma Bridge** from **Plugins → Development**, paste the same
   token into the plugin panel, and click **Connect**. Keep the panel open.
5. Call `figma_plugin_status` to verify the connection, then edit the exact
   open document with `figma_execute_actions`. `expectedFileName` must match
   the open file name exactly. File names are not unique identifiers, so
   confirm the correct document is open before applying edits.

The bridge binds only to `127.0.0.1:39518`; requests require the bearer token.
The plugin manifest permits that endpoint only for local development. Stop the
bridge process when finished. Actions time out after 45 seconds. Batches run in
order; if an action fails, earlier edits remain and the error includes the
failed action index. A timed-out operation may still finish in Figma; verify
the document before retrying it.

## Supported actions

`figma_execute_actions` accepts an ordered array (1–100 entries). Every action
has a `type`.

- Nodes: `create_node` (`nodeType`: `frame`, `rectangle`, `ellipse`, or
  `text`), `update_node`, `delete_node`, `move_node`, `clone_node`,
  `reorder_node`, `group_nodes`, `ungroup_node`.
- Components: `create_component`, `create_component_set`, `create_instance`,
  `detach_instance`, `swap_instance`, `get_component_properties`, and
  `update_component_properties`.
- Text, styling, and layout: `update_node.properties` supports text content and
  styles, fills/strokes, opacity, geometry, and Auto Layout fields. Colors may
  be six-digit hex strings such as `#6750A4`, or Figma paint objects.
- Assets: `import_svg` imports editable vector layers; `create_image` accepts
  base64-encoded image bytes.
- Organization: `create_page`, `rename_page`, `delete_page`, and
  `create_section`.
- Variables: `create_variable_collection`, `create_variable`,
  `set_variable_value`, and `delete_variable`.
- Read: `get_selection` returns the current selection.

Example action batch:

```json
{
  "expectedFileName": "Mobile App",
  "actions": [
    {
      "type": "update_node",
      "nodeId": "123:456",
      "properties": {
        "name": "Primary Button",
        "fills": "#6750A4",
        "cornerRadius": 12
      }
    }
  ]
}
```

The plugin uses the current open file only. It never uses Figma REST write
endpoints for node editing, and it does not run headlessly in CI.
