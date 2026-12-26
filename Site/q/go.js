// A quote link, spokenmargins.com/q#… (docs/quote-links.md), opens in the web listener with its # part, which holds
// the episode, the quote and the notes and is never sent to a server.
(function () {
  var to = 'https://app.spokenmargins.com/q/' + window.location.hash;
  document.getElementById('open').href = to;
  window.location.replace(to);
})();
