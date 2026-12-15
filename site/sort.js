// Click a column title to sort the table by it, again to reverse.
document.querySelectorAll('th').forEach((th, i) => th.addEventListener('click', () => {
  const table = th.closest('table');
  const rows = [...table.rows].slice(1);
  const value = row => row.cells[th.cellIndex].textContent;
  const number = text => parseFloat(text.replace(/^size=/, ''));
  rows.sort((a, b) => isNaN(number(value(a))) || isNaN(number(value(b)))
    ? value(a).localeCompare(value(b)) : number(value(a)) - number(value(b)));
  if (th.dataset.up) rows.reverse();
  th.dataset.up = th.dataset.up ? '' : '1';
  table.tBodies[0].append(...rows);
}));
