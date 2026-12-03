{{CHAT_WIDGET_JS}}(function () {
  var reg = document.getElementById('icRegister');
  if (!reg) return;
  var existing = document.querySelector('a[href*="register"], a[href*="self-registration"]');
  if (existing) { reg.setAttribute('href', existing.getAttribute('href')); }
  else { reg.style.display = 'none'; }
})();