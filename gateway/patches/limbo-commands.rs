//! Command tree advertised to 1.13+ clients while they are in limbo.
//!
//! `/login` and `/register` are handled by the auth limbo `on_command` hook,
//! not the CommandManager, so they are never injected into a backend
//! `CCommands` packet. Limbo also has no backend, so no command tree is
//! sent unless we send one here. Without it, 1.13+ clients treat the
//! commands as unknown (red "unknown or incomplete command" hint) even
//! though Enter still works.

use infrarust_protocol::packets::play::commands::{CCommands, CommandNode, string_parser};
use infrarust_protocol::registry::PacketRegistry;
use infrarust_protocol::version::ProtocolVersion;

use crate::error::CoreError;
use crate::session::client_bridge::ClientBridge;
use crate::util::packets::encode_packet;

/// Greedy string argument (`brigadier:string` mode 2).
const GREEDY_PHRASE: i32 = 2;

/// Labels the auth plugin accepts in `on_command`. There is no `/logout`.
const AUTH_LIMBO_COMMANDS: &[&str] = &["login", "l", "register", "reg"];

pub(crate) fn build_limbo_command_tree(version: ProtocolVersion) -> Result<CCommands, CoreError> {
    let greedy = string_parser(GREEDY_PHRASE, version).map_err(CoreError::from)?;
    let mut commands = CCommands {
        nodes: vec![CommandNode::root()],
        root_index: 0,
    };
    let args_idx = commands.nodes.len() as i32;
    commands
        .nodes
        .push(CommandNode::argument("args", greedy, None));
    for label in AUTH_LIMBO_COMMANDS {
        let cmd_idx = commands.nodes.len() as i32;
        let mut node = CommandNode::literal_executable(label);
        node.children.push(args_idx);
        commands.nodes.push(node);
        commands.nodes[0].children.push(cmd_idx);
    }
    Ok(commands)
}

pub(crate) async fn send_limbo_command_tree(
    client: &mut ClientBridge,
    version: ProtocolVersion,
    registry: &PacketRegistry,
) -> Result<(), CoreError> {
    if version.less_than(ProtocolVersion::V1_13) {
        return Ok(());
    }
    let tree = build_limbo_command_tree(version)?;
    let frame = encode_packet(&tree, version, registry)?;
    client.write_frame(&frame).await
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]

    use super::*;

    fn root_names(cmds: &CCommands) -> Vec<&str> {
        cmds.nodes[cmds.root_index as usize]
            .children
            .iter()
            .filter_map(|&i| cmds.nodes[i as usize].name())
            .collect()
    }

    #[test]
    fn auth_limbo_tree_lists_login_and_register_aliases() {
        let tree = build_limbo_command_tree(ProtocolVersion::V26_2).unwrap();
        assert_eq!(root_names(&tree), ["login", "l", "register", "reg"]);
        assert!(tree.nodes[1].executable, "args node should be executable");
    }
}
