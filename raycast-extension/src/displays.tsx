import { Action, ActionPanel, Color, Form, Icon, List, Toast, open, showToast, useNavigation } from "@raycast/api";
import { useCachedPromise } from "@raycast/utils";
import { Display, focusDisplay, listDisplays, setLabel } from "./lib/hs";

const ACCESSIBILITY_PANE = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility";

function messageOf(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

export default function Displays() {
  const { data, isLoading, error, revalidate } = useCachedPromise(listDisplays, [], {
    keepPreviousData: true,
  });

  if (error) {
    return (
      <List>
        <List.EmptyView
          icon={Icon.ExclamationMark}
          title="Hammerspoon is not available"
          description={messageOf(error)}
          actions={
            <ActionPanel>
              <Action
                title="Open Hammerspoon"
                icon={Icon.AppWindow}
                onAction={() => open("/Applications/Hammerspoon.app")}
              />
              <Action title="Retry" icon={Icon.ArrowClockwise} onAction={revalidate} />
            </ActionPanel>
          }
        />
      </List>
    );
  }

  const displays = data?.displays ?? [];

  return (
    <List isLoading={isLoading} searchBarPlaceholder="Search displays…">
      {!isLoading && data && !data.accessibility ? (
        <List.Item
          icon={{ source: Icon.ExclamationMark, tintColor: Color.Red }}
          title="Accessibility permission not granted"
          subtitle="Displays can be listed, but focus cannot be moved"
          actions={
            <ActionPanel>
              <Action title="Open Accessibility Settings" icon={Icon.Gear} onAction={() => open(ACCESSIBILITY_PANE)} />
              <Action title="Refresh" icon={Icon.ArrowClockwise} onAction={revalidate} />
            </ActionPanel>
          }
        />
      ) : null}

      {displays.map((display) => (
        <DisplayItem key={display.key} display={display} onChanged={revalidate} />
      ))}

      {!isLoading && displays.length === 0 ? (
        <List.EmptyView icon={Icon.Monitor} title="No displays found" description="Hammerspoon reported no displays." />
      ) : null}
    </List>
  );
}

function DisplayItem({ display, onChanged }: { display: Display; onChanged: () => void }) {
  const accessories: List.Item.Accessory[] = [];

  if (display.main) {
    accessories.push({ tag: { value: "Main", color: Color.Blue } });
  }
  if (display.builtin) {
    accessories.push({ tag: { value: "Built-in", color: Color.SecondaryText } });
  }
  accessories.push({ text: `${display.width}×${display.height}` });
  if (display.topApp) {
    accessories.push({ text: display.topApp, tooltip: display.topTitle || display.topApp });
  }

  return (
    <List.Item
      icon={display.builtin ? Icon.Desktop : Icon.Monitor}
      title={display.label}
      subtitle={display.label === display.name ? undefined : display.name}
      accessories={accessories}
      actions={
        <ActionPanel>
          <Action
            title={`Focus Display ${display.index}`}
            icon={Icon.ArrowRight}
            onAction={() => focusAndReport(display)}
          />
          <Action.Push
            title="Rename Label"
            icon={Icon.Pencil}
            target={<RenameForm display={display} onSaved={onChanged} />}
          />
          <Action.CopyToClipboard title="Copy Display Name" content={display.name} />
          <Action.CopyToClipboard title="Copy Display UUID" content={display.key} />
          <Action
            title="Refresh"
            icon={Icon.ArrowClockwise}
            shortcut={{ modifiers: ["cmd", "shift"], key: "r" }}
            onAction={onChanged}
          />
        </ActionPanel>
      }
    />
  );
}

async function focusAndReport(display: Display) {
  try {
    const result = await focusDisplay(display.index);
    await showToast(
      result.ok
        ? { style: Toast.Style.Success, title: `Focused ${result.label}` }
        : { style: Toast.Style.Failure, title: `No window on ${result.label}` },
    );
  } catch (error) {
    await showToast({
      style: Toast.Style.Failure,
      title: "Could not focus display",
      message: messageOf(error),
    });
  }
}

function RenameForm({ display, onSaved }: { display: Display; onSaved: () => void }) {
  const { pop } = useNavigation();

  return (
    <Form
      navigationTitle={`Rename ${display.name}`}
      actions={
        <ActionPanel>
          <Action.SubmitForm
            title="Save Label"
            onSubmit={async (values: { label: string }) => {
              try {
                await setLabel(display.key, values.label);
                await showToast({ style: Toast.Style.Success, title: "Label saved" });
                onSaved();
                pop();
              } catch (error) {
                await showToast({
                  style: Toast.Style.Failure,
                  title: "Could not save label",
                  message: messageOf(error),
                });
              }
            }}
          />
        </ActionPanel>
      }
    >
      <Form.TextField
        id="label"
        title="Label"
        placeholder={display.name}
        defaultValue={display.label === display.name ? "" : display.label}
        info="Hotkey slots are positional, so labels are only cosmetic. Clear the field to reset."
      />
      <Form.Description title="Hardware UUID" text={display.key} />
    </Form>
  );
}
