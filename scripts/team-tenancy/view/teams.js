"use strict";

const byId = id => document.getElementById(id);
const dialog = byId("change");
const receipt = byId("receipt");
const key = "teams-session";
let token = sessionStorage.getItem(key);
let timer;
let refreshing = false;
let lab = false;

function unpair() {
  sessionStorage.removeItem(key);
  token = null;
  clearTimeout(timer);
  dialog.close();
  byId("actions").hidden = byId("workspace").hidden = true;
  byId("rows").replaceChildren();
  receipt.hidden = true;
  for (const id of ["response", "progress", "saved", "diff"]) byId(id).textContent = "";
  byId("pair").hidden = false;
  byId("code").focus();
}

async function api(path, method = "GET", data) {
  const headers = {};
  if (token) headers["X-Teams-Session"] = token;
  if (data) headers["Content-Type"] = "application/json";
  let response, body;
  try {
    response = await fetch(path, {
      method, headers, body: JSON.stringify(data), signal: AbortSignal.timeout(60000),
      cache: "no-store", credentials: "omit", mode: "same-origin", redirect: "error",
    });
    body = await response.json();
  } catch {
    throw new Error("Teams API unavailable. Check just serve-teams and refresh before retrying a change.");
  }
  if (!response.ok) {
    if (response.status === 401) unpair();
    throw new Error([body.error || "Request refused.", body.hint].filter(Boolean).join(" "));
  }
  return body;
}

byId("pair").onsubmit = async event => {
  event.preventDefault();
  const code = byId("code").value;
  byId("code").value = "";
  byId("pair-button").disabled = true;
  try {
    const paired = await api("/api/pair", "POST", { code });
    sessionStorage.setItem(key, paired.token);
    token = paired.token;
    await refresh();
  } catch (error) {
    byId("error").textContent = error.message;
  } finally {
    byId("pair-button").disabled = false;
  }
};

function node(tag, text) {
  const el = document.createElement(tag);
  el.textContent = text;
  return el;
}

function row(team) {
  const tr = document.createElement("tr");
  tr.insertCell().append(node("strong", team.name));
  tr.insertCell().append(node("code", team.namespace));
  const status = tr.insertCell();
  const phase = node("span", team.phase);
  phase.className = "phase";
  phase.dataset.phase = team.phase;
  status.append(phase);
  if (team.reason) status.append(node("small", team.reason));
  const action = tr.insertCell();
  if (team.deletable && team.revision) {
    const button = node("button", "Delete");
    button.className = "danger";
    button.setAttribute("aria-label", "Delete " + team.name);
    button.onclick = () => openChange(team);
    action.append(button);
  } else {
    action.append(node("small", team.deleteReason || "Deletion unavailable"));
  }
  return tr;
}

function operationStatus({ operation, observedAt }) {
  if (!operation) return "";
  const { name, phase, client, publishedAt } = operation;
  let text = name + " · " + phase + " · " + (client === "cli" ? "osp" : "Portal");
  if (phase === "Deleted" && operation.cellsGone) {
    text += " · Verified removal of the namespace, access, group and recorded cells.";
  }
  if (publishedAt && ["Reconciling", "Deleting"].includes(phase)) {
    text += " · " + Math.max(0, Math.floor(observedAt - publishedAt)) + " s since publication. ";
    text += phase === "Deleting"
      ? "Allow 30 s to revoke access and start deletion, then 180 s for cleanup."
      : "Allow 30 s for the namespace and access, and 120 s for all three cells.";
  }
  return text;
}

async function refresh() {
  if (!token || refreshing || dialog.open || document.hidden) return;
  clearTimeout(timer);
  refreshing = true;
  byId("pair").hidden = true;
  byId("actions").hidden = false;
  byId("refresh").disabled = byId("create").disabled = true;
  for (const button of byId("rows").querySelectorAll("button")) button.disabled = true;
  byId("refresh").textContent = "Refreshing…";
  byId("error").textContent = "";
  let delay = 15000;
  try {
    const data = await api("/api/teams");
    const { mode, target, observedAt, teams, hash, operation } = data;
    if (!Number.isFinite(observedAt) || Math.abs(Date.now() / 1000 - observedAt) > 60) {
      throw new Error("Observation is stale. Check the workstation and server clocks, then refresh.");
    }
    lab = mode === "lab";
    byId("target").textContent = (lab ? "Lab" : "Review") + " · " + target;
    byId("policy").textContent = lab
      ? "This session can publish demo-orbit once and remove it. Start a new session after cleanup to repeat."
      : "Changes prepare one team file for review. Publication follows pull request approval and merge.";
    byId("progress").textContent = operationStatus(data);
    if (operation?.revision !== receipt.dataset.revision) receipt.hidden = true;
    byId("next").hidden = operation?.phase !== "Awaiting review";
    byId("observed").textContent = "Observed " + new Date(observedAt * 1000).toISOString();
    byId("snapshot").textContent = "Snapshot " + hash.slice(0, 12);
    byId("response").textContent = JSON.stringify(data, (k, v) => k === "session" ? undefined : v, 2);
    byId("rows").replaceChildren(...teams.map(row));
    byId("workspace").hidden = false;
    byId("create").disabled = Boolean(operation && (lab || !["Ready", "Deleted"].includes(operation.phase)));
    if (teams.some(team => ["Reconciling", "Deleting"].includes(team.phase))) delay = 5000;
  } catch (error) {
    byId("workspace").hidden = true;
    byId("error").textContent = error.message;
  } finally {
    refreshing = false;
    byId("refresh").disabled = false;
    byId("refresh").textContent = "Refresh";
    if (token) timer = setTimeout(refresh, delay);
  }
}

function closeChange() {
  dialog.close();
  refresh();
}

// Capture the displayed revision for both preview and submission. An intervening CLI
// change must not silently retarget a deletion to a new team with the same name.
function openChange(team) {
  const deleting = Boolean(team);
  const name = team?.name;
  const path = deleting ? "/api/teams/" + encodeURIComponent(name) : "/api/teams";
  const method = deleting ? "DELETE" : "POST";
  const submit = byId("submit");
  const preview = byId("preview");
  const confirm = byId("confirm");
  const problem = byId("problem");
  const form = byId("request");
  let intent;
  form.reset();
  byId("cancel").textContent = "Cancel";
  problem.textContent = "";
  byId("heading").textContent = deleting ? "Delete " + name : "Create a team";
  byId("context").textContent = deleting ? "Namespace " + team.namespace : byId("policy").textContent;
  byId("addition").hidden = byId("addition").disabled = deleting;
  byId("removal").hidden = byId("removal").disabled = !deleting;
  byId("prompt").textContent = deleting ? "Type " + name + " to confirm deletion" : "";
  submit.textContent = deleting ? "Delete team" : "Create team";
  submit.classList.toggle("danger", deleting);
  submit.hidden = byId("diff").hidden = true;
  preview.hidden = false;
  preview.disabled = deleting;
  confirm.oninput = () => { preview.disabled = confirm.value !== name; };
  dialog.showModal();
  (deleting ? confirm : byId("name")).focus();

  async function send(dryRun) {
    problem.textContent = "";
    const button = dryRun ? preview : submit;
    const label = button.textContent;
    button.textContent = dryRun ? "Checking…" : "Submitting…";
    button.disabled = byId("cancel").disabled = true;
    byId("addition").disabled = byId("removal").disabled = true;
    try {
      const result = await api(path, method, { ...intent, dryRun });
      if (dryRun) {
        byId("diff").textContent = result.diff;
        byId("context").textContent = result.namespace + " · " + (lab
          ? "Confirm to publish to the lab." : "Confirm to prepare this change for review.");
        byId("addition").hidden = byId("removal").hidden = preview.hidden = true;
        submit.hidden = byId("diff").hidden = false;
      } else {
        byId("outcome").textContent = (deleting ? "Removal diff · " : "Creation diff · ") + result.name;
        byId("next").textContent = result.reason;
        byId("saved").textContent = result.diff;
        receipt.dataset.revision = result.revision;
        receipt.hidden = false;
        receipt.open = result.phase === "Awaiting review";
        closeChange();
      }
    } catch (error) {
      (dialog.open ? problem : byId("error")).textContent = error.message;
      byId("addition").disabled = deleting;
      byId("removal").disabled = !deleting;
      if (!dryRun) {
        submit.hidden = true;
        byId("cancel").textContent = "Close and refresh";
      }
    } finally {
      button.textContent = label;
      button.disabled = byId("cancel").disabled = false;
    }
  }

  form.onsubmit = event => {
    event.preventDefault();
    if (preview.disabled || preview.hidden || (deleting && confirm.value !== name)) return;
    intent = deleting ? { confirm: confirm.value, revision: team.revision } : {
      name: byId("name").value, displayName: byId("display").value,
      codeowners: byId("owners").value.split(",").map(handle => handle.trim()),
    };
    send(true);
  };
  submit.onclick = () => send(false);
}

byId("cancel").onclick = closeChange;
dialog.oncancel = event => {
  event.preventDefault();
  if (!byId("cancel").disabled) closeChange();
};
document.addEventListener("visibilitychange", refresh);
byId("refresh").onclick = refresh;
byId("create").onclick = () => openChange();
if (token) refresh();
else unpair();
