// The share selectors are also used by gequbao-quark-extension/content/quark.js.
(function (sharePath, mayDownload) {
  const isPan = location.origin === 'https://pan.quark.cn';
  const isAccount = ['https://uop.quark.cn', 'https://account.quark.cn'].includes(location.origin);
  if ((!isPan && !isAccount) || !document.body) return 'loading';

  const visible = (element) => element?.getClientRects().length &&
    getComputedStyle(element).visibility === 'visible';
  const loginText = /扫码登录|手机号登录|登录夸克|登录后下载|请先登录/;
  const dialogs = [...document.querySelectorAll('[role="dialog"], .ant-modal-content')].filter(visible);
  if (dialogs.some((dialog) => loginText.test(dialog.innerText)) ||
      ((isAccount || /^\/(?:login|signin)(?:\/|$)/i.test(location.pathname)) &&
        loginText.test(document.body.innerText))) return 'login';
  if (dialogs.some((dialog) => /下载客户端|打开夸克客户端|客户端中下载/.test(dialog.innerText))) return 'client';
  if (!isPan) return 'loading';
  if (location.pathname.replace(/\/$/, '') !== sharePath) {
    return document.readyState === 'complete' && /^\/(?:list)?\/?$/.test(location.pathname)
      ? 'home' : 'loading';
  }
  if (/分享已取消|分享[^\n]*失效|文件已删除|链接不存在|文件不存在/.test(document.body.innerText)) return 'expired';
  if (!mayDownload) return 'waiting';
  if (dialogs.length) return 'loading';

  const rows = [...document.querySelectorAll('tbody tr.ant-table-row')].filter(visible);
  const download = document.querySelector('.share-download');
  if (!rows.length || !visible(download)) return 'loading';
  const filename = rows[0].querySelector('.filename-text')?.textContent.trim();
  if (!filename) return 'loading';
  if (rows.length !== 1 || !/\.mp3$/i.test(filename)) return 'ambiguous';
  const checkbox = rows[0].querySelector('input.ant-checkbox-input[type="checkbox"]');
  if (!visible(checkbox) || checkbox.disabled) return 'loading';
  if (!checkbox.checked) {
    checkbox.click();
    return 'loading';
  }
  if (download.disabled || download.getAttribute('aria-disabled') === 'true') return 'loading';
  download.click();
  return 'clicked';
})
