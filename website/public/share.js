const APP_STORE_ID = "6850870336";
const CUSTOM_URL_SCHEME = "ffminimusic";
const HASH_ID_PATTERN = /^[A-Za-z0-9_-]{8,128}$/;

function formatBytes(bytes) {
  const num = Number(bytes);
  if (!Number.isFinite(num) || num <= 0) return "";
  const units = ["B", "KB", "MB", "GB"];
  let value = num;
  let unitIndex = 0;
  while (value >= 1000 && unitIndex < units.length - 1) {
    value /= 1000;
    unitIndex += 1;
  }
  const decimals = unitIndex >= 2 ? 1 : 0;
  return `${value.toFixed(decimals)} ${units[unitIndex]}`;
}

function trackCountLabel(count) {
  return `${count} ${count === 1 ? "track" : "tracks"}`;
}

function extractHashId(pathname) {
  const match = /^\/s\/([^/]+)\/?$/.exec(pathname);
  if (!match) return null;
  try {
    const decoded = decodeURIComponent(match[1]);
    return HASH_ID_PATTERN.test(decoded) ? decoded : null;
  } catch {
    return null;
  }
}

function showMissing() {
  document.title = "Share Link Unavailable — FFmini Music";
  document.getElementById("share-loading").hidden = true;
  document.getElementById("share-content").hidden = true;
  document.getElementById("share-missing").hidden = false;
}

function renderSummary(trackCount, totalBytes) {
  const parts = [trackCountLabel(trackCount)];
  const sizeText = formatBytes(totalBytes);
  if (sizeText) parts.push(sizeText);
  document.getElementById("share-meta").textContent = parts.join(" · ");
}

function renderShareHeader(share, hashId) {
  const encodedHash = encodeURIComponent(hashId);
  const title = share.name || "Shared Music";
  document.title = `${title} — FFmini Music`;
  document.getElementById("share-title").textContent = title;
  renderSummary(Number(share.trackCount) || 0, 0);

  const openLink = document.getElementById("open-in-app-link");
  openLink.href = `${CUSTOM_URL_SCHEME}://share/${encodedHash}`;

  const banner = document.getElementById("apple-itunes-banner");
  if (banner) {
    banner.setAttribute(
      "content",
      `app-id=${APP_STORE_ID}, app-argument=${window.location.origin}/s/${encodedHash}`
    );
  }

  document.getElementById("share-loading").hidden = true;
  document.getElementById("share-missing").hidden = true;
  document.getElementById("share-content").hidden = false;
}

function renderTracks(payload) {
  const loadingEl = document.getElementById("share-tracks-loading");
  const cardEl = document.getElementById("share-tracks-card");
  const fallbackEl = document.getElementById("share-tracks-fallback");
  const listEl = document.getElementById("share-track-list");
  const countEl = document.getElementById("share-tracks-count");

  loadingEl.hidden = true;

  const tracks = Array.isArray(payload?.tracks) ? payload.tracks : [];
  if (tracks.length === 0) {
    cardEl.hidden = true;
    fallbackEl.hidden = false;
    return;
  }

  if (typeof payload.name === "string" && payload.name.trim()) {
    const cleanName = payload.name.trim();
    document.title = `${cleanName} — FFmini Music`;
    document.getElementById("share-title").textContent = cleanName;
  }

  renderSummary(tracks.length, payload.totalBytes);
  countEl.textContent = trackCountLabel(tracks.length);

  const fragment = document.createDocumentFragment();
  tracks.forEach((track, idx) => {
    const li = document.createElement("li");
    li.className = "share-track";

    const indexSpan = document.createElement("span");
    indexSpan.className = "share-track__index";
    indexSpan.textContent = String(idx + 1);

    const infoDiv = document.createElement("div");
    infoDiv.className = "share-track__info";

    const titleDiv = document.createElement("div");
    titleDiv.className = "share-track__title";
    titleDiv.textContent = track.title || `Track ${idx + 1}`;

    const metaDiv = document.createElement("div");
    metaDiv.className = "share-track__meta";
    const metaParts = [track.format || "AUDIO"];
    const sizeLabel = formatBytes(track.size);
    if (sizeLabel) metaParts.push(sizeLabel);
    metaDiv.textContent = metaParts.join(" · ");

    infoDiv.append(titleDiv, metaDiv);
    li.append(indexSpan, infoDiv);
    fragment.append(li);
  });

  listEl.replaceChildren(fragment);
  fallbackEl.hidden = true;
  cardEl.hidden = false;
}

function showTracksFallback() {
  document.getElementById("share-tracks-loading").hidden = true;
  document.getElementById("share-tracks-card").hidden = true;
  document.getElementById("share-tracks-fallback").hidden = false;
}

async function init() {
  const hashId = extractHashId(window.location.pathname);
  if (!hashId) {
    showMissing();
    return;
  }

  const encodedHash = encodeURIComponent(hashId);
  const sharePromise = fetch(`/api/shares/${encodedHash}`, {
    headers: { Accept: "application/json" }
  });
  const tracksPromise = fetch(`/api/shares/${encodedHash}/tracks`, {
    headers: { Accept: "application/json" }
  });

  try {
    const shareRes = await sharePromise;
    if (!shareRes.ok) {
      showMissing();
      return;
    }
    const shareBody = await shareRes.json();
    if (!shareBody?.share) {
      showMissing();
      return;
    }
    renderShareHeader(shareBody.share, hashId);
  } catch {
    showMissing();
    return;
  }

  try {
    const tracksRes = await tracksPromise;
    if (!tracksRes.ok) {
      showTracksFallback();
      return;
    }
    const tracksBody = await tracksRes.json();
    renderTracks(tracksBody);
  } catch {
    showTracksFallback();
  }
}

init();
