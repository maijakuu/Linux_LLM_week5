"use strict";
const form = document.querySelector("#chat-form");
const input = document.querySelector("#message");
const messages = document.querySelector("#messages");
const statusText = document.querySelector("#status");
const send = document.querySelector("#send");
const csrf = document.querySelector('meta[name="csrf-token"]').content;
let ready = false;

function showMessage(role, content) {
  messages.querySelector(".empty")?.remove();
  const article = document.createElement("article");
  article.className = "message";
  const author = document.createElement("strong");
  author.textContent = role === "user" ? "You" : "Local model";
  const text = document.createElement("p");
  text.textContent = content;
  article.append(author, text);
  messages.append(article);
  messages.scrollTop = messages.scrollHeight;
}

async function loadHistory() {
  try {
    const response = await fetch("/viikko5/api/history", { cache: "no-store" });
    const data = await response.json();
    if (!response.ok) throw new Error(data.error || "History could not be loaded.");
    messages.replaceChildren();
    if (data.messages.length === 0) {
      const empty = document.createElement("p");
      empty.className = "empty";
      empty.textContent = "Your conversation is empty. Send a message to begin.";
      messages.append(empty);
    }
    data.messages.forEach(message => showMessage(message.role, message.content));
    ready = true;
    send.disabled = false;
  } catch (error) {
    statusText.textContent = error.message + " Reload this page to try again.";
  }
}

form.addEventListener("submit", async event => {
  event.preventDefault();
  if (!ready || send.disabled || !input.value.trim()) return;
  const message = input.value.trim();
  send.disabled = true;
  input.disabled = true;
  statusText.textContent = "The local model is thinking…";
  try {
    const response = await fetch("/viikko5/api/chat", {
      method: "POST",
      headers: { "Content-Type": "application/json", "X-CSRF-Token": csrf },
      body: JSON.stringify({ message })
    });
    const data = await response.json();
    if (!response.ok) throw new Error(data.error || "The message could not be sent.");
    showMessage("user", message);
    showMessage("assistant", data.reply);
    input.value = "";
    statusText.textContent = "Reply saved to your conversation.";
  } catch (error) {
    statusText.textContent = error.message;
  } finally {
    send.disabled = false;
    input.disabled = false;
    input.focus();
  }
});
loadHistory();
