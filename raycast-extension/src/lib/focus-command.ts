import { showHUD, showToast, Toast } from "@raycast/api";
import { focusDisplay } from "./hs";

/**
 * Build the entry point for a "Focus Display N" command.
 *
 * These exist so the action is reachable from the Raycast palette and can carry
 * a Raycast hotkey. The hotkeys actually in use are registered by Hammerspoon.
 */
export function makeFocusCommand(index: number) {
  return async function Command() {
    try {
      const result = await focusDisplay(index);

      if (!result.ok) {
        await showHUD(`No window on ${result.label}`);
        return;
      }

      await showHUD(`Focused ${result.label}`);
    } catch (error) {
      await showToast({
        style: Toast.Style.Failure,
        title: `Could not focus display ${index}`,
        message: error instanceof Error ? error.message : String(error),
      });
    }
  };
}
