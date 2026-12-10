// prospecting/openAccount.js
//
// Open an account's detail in the Accounts tab from anywhere in Prospecting.
// App listens for the 'navigate' event and hands accountId to AccountsView
// (the same deep link Deals and Cases already use).

export function openAccount(accountId) {
  if (!accountId) return;
  window.dispatchEvent(new CustomEvent('navigate', { detail: { tab: 'accounts', accountId } }));
}
