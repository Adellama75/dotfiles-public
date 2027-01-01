export type TodoText = string

declare module 'claude-code' {
  interface PluginState {
    todo: { text: Shaped<TodoText>; label: Shaped<TodoText> }
  }
}
