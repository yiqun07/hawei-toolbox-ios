const total = Array.from(document.querySelectorAll('.course-content-tit'))
    .find(tab => tab.textContent.trim() === '总课表' && tab.getClientRects().length);
if (total && !total.classList.contains('on')) {
    if (selectTotal) total.click();
    return null;
}
const term = document.querySelector('.coursehead-xqkcblist-tit');
const weekdays = Array.from('一二三四五六日', day => '星期' + day);
const groups = Array.from(document.querySelectorAll('.ivu-table-wrapper')).concat(
    Array.from(document.querySelectorAll('table')).filter(table => !table.closest('.ivu-table-wrapper')));
for (const group of groups) {
    if (!group.getClientRects().length) continue;
    const header = Array.from(group.querySelectorAll('tr')).find(row => weekdays.every((day, index) =>
        row.cells[index + 1]?.textContent.trim().replace('星期天', '星期日') === day));
    if (!header || (!total && !term)) continue;
    const rows = [['', ...weekdays]];
    let hasCourse = false;
    for (const row of group.querySelectorAll('tr')) {
        const cells = Array.from(row.cells);
        if (cells.length < 8 || !cells[0].textContent.trim().startsWith('第')) continue;
        const values = [cells[0].textContent.trim()];
        for (const cell of cells.slice(1, 8)) {
            const cards = Array.from(cell.querySelectorAll('.ivu-card-body'));
            let value = cards.map(card => {
                const span = card.querySelector('.codedd-wrap > span');
                return span ? span.textContent : (card.innerText || card.textContent);
            }).join('\n');
            if (!value) value = cell.innerText || cell.textContent;
            if (/周\]/.test(value) && /第\s*\d+(?:\s*[-–—－~至]\s*\d+)?\s*节/.test(value)) hasCourse = true;
            values.push(value.trim());
        }
        rows.push(values);
    }
    if (hasCourse) {
        const payload = JSON.stringify({term: term?.textContent.trim() || '', rows});
        if (payload.length <= 120000) return payload;
    }
}
return null;
