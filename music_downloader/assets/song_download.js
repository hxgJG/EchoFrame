(function (songPath, mayPrepare) {
  if (!['https://www.gequbao.com', 'https://gequbao.com'].includes(location.origin) ||
      location.pathname.replace(/\/$/, '') !== songPath ||
      document.readyState !== 'complete') return 'loading';

  const button = document.querySelector('a#btn-download-mp3');
  if (!button) return 'unavailable';
  const dialogs = [...document.querySelectorAll('.jconfirm-box')]
    .filter(dialog => dialog.getClientRects().length && getComputedStyle(dialog).visibility === 'visible');

  if (dialogs.some(dialog => dialog.innerText.includes('播放资源加载超时'))) {
    return 'mediaTimeout';
  }
  // The site fills the button's href before its countdown ends. Wait for the download choice.
  if (dialogs.some(dialog => dialog.innerText.includes('直链下载通道'))) {
    const href = button.getAttribute('href');
    if (!href) return 'unavailable';
    try {
      const url = new URL(href, location.href);
      if (['https://kw-lv.kuwo.cn', 'https://kw-er.kuwo.cn'].includes(url.origin) &&
          !url.username && !url.password && /\.mp3$/i.test(url.pathname)) return url.href;
    } catch (_) {
      return 'unavailable';
    }
    return 'unavailable';
  }
  if (mayPrepare && !dialogs.length) {
    // The page may load a preview to prepare the download. Keep it silent.
    document.querySelectorAll('audio, video').forEach(media => { media.muted = true; });
    document.addEventListener('play', event => {
      if (event.target instanceof HTMLMediaElement) event.target.muted = true;
    }, true);
    button.click();
    return 'preparing';
  }
  return 'loading';
})
