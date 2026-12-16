// Click a column title to sort the table by it, again to reverse.
document.querySelectorAll('th').forEach(th => th.addEventListener('click', () => {
  const table = th.closest('table');
  const rows = [...table.rows].slice(1);
  // A data-key, such as the rank of a status, sorts before the text.
  const value = row => {
    const cell = row.cells[th.cellIndex];
    const key = cell.querySelector('[data-key]');
    return key ? key.dataset.key : cell.textContent;
  };
  const number = text => parseFloat(text.replace(/^size=/, ''));
  rows.sort((a, b) => isNaN(number(value(a))) || isNaN(number(value(b)))
    ? value(a).localeCompare(value(b)) : number(value(a)) - number(value(b)));
  const order = th.dataset.sort === 'up' ? 'down' : 'up';
  if (order === 'down') rows.reverse();
  table.querySelectorAll('th').forEach(other => delete other.dataset.sort);
  th.dataset.sort = order;
  table.tBodies[0].append(...rows);
}));
