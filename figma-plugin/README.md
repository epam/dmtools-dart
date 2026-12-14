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

   By default the bridge listens on `127.0.0.1:39518` (loopback). To let a
   Figma desktop on **another machine** connect, bind it to an address that
   machine can reach (VPN / Tailscale / LAN):

   ```sh
   dart run bin/dmtools.dart figma-plugin-bridge --host 100.64.0.12 --port 39518
   # or persist it: FIGMA_PLUGIN_BRIDGE_BIND=100.64.0.12 in dmtools.env
   ```

   On the DMTools side (CI runner or another workstation) point the clients
   at the same address with `FIGMA_PLUGIN_BRIDGE_URL=http://100.64.0.12:39518`
   in that machine's `dmtools.env`. The token must match on both sides. Keep a
   non-loopback bridge on a trusted network or behind a TLS tunnel — the
   bridge itself serves plain HTTP with bearer auth only.

3. In Figma Design, select **Plugins → Development → Import plugin from
   manifest** and choose this folder's `manifest.json`. If Figma asks for a
   development plugin ID, generate one and keep it in your local manifest.
4. Run **DMTools Figma Bridge** from **Plugins → Development**, paste the same
   token into the plugin panel, and click **Connect**. Keep the panel open.
   The **Bridge URL** field defaults to `http://localhost:39518`; for a remote
   bridge enter the address it is bound to (e.g. `http://100.64.0.12:39518`).
   Development plugins only reach hosts listed in `manifest.json →
   networkAccess.devAllowedDomains`, so add the remote host there before
   importing the plugin; the value is remembered in the plugin's local storage.
5. Call `figma_plugin_status` to verify the connection, then edit the exact
   open document with `figma_execute_actions`. `expectedFileName` must match
   the open file name exactly. File names are not unique identifiers, so
   confirm the correct document is open before applying edits.

Click **Disconnect** to stop receiving new edits without closing the panel.
Edits already sent to Figma can still finish. If the bridge stops responding,
the panel shows a disconnect message and offers **Connect** again. The CLI's
`figma_plugin_status` can still show the plugin as connected for up to 10 seconds
after its last poll.

The bridge binds to `127.0.0.1:39518` unless `--host` / `FIGMA_PLUGIN_BRIDGE_BIND`
says otherwise; requests require the bearer token. The plugin manifest permits
only the listed endpoints (`http://localhost:39518` by default) for development.
Figma rejects raw IPs such as `127.0.0.1` in `devAllowedDomains` ("must be a valid
URL"), so the plugin must reach the bridge through `localhost` even though the
bridge itself binds to `127.0.0.1`. Stop the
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
- Render: `export_node` (`nodeId`, `format` `PNG` or `JPG`, `scale` 0.01–4,
  default PNG at 1x) renders a node through the plugin, so no Figma REST token
  is needed. `figma_execute_actions` saves the image to a file under the system
  temp directory (`dmtools_figma_cache`) and returns its `path` plus `bytes`
  instead of base64. Images above ~1.1 MB, or batches whose images together
  exceed that, are rejected; lower the `scale` or export fewer nodes per batch.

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
