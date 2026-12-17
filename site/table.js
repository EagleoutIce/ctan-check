// Click a column title to sort the table by it, again to reverse, a third time for
// the order the page came with.
document.querySelectorAll('table').forEach(table =>
  [...table.rows].slice(1).forEach((row, i) => { row.dataset.index = i; }));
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
  const order = { up: 'down', down: '' }[th.dataset.sort] ?? 'up';
  rows.sort((a, b) => !order ? a.dataset.index - b.dataset.index
    : isNaN(number(value(a))) || isNaN(number(value(b)))
      ? value(a).localeCompare(value(b)) : number(value(a)) - number(value(b)));
  if (order === 'down') rows.reverse();
  table.querySelectorAll('th').forEach(other => delete other.dataset.sort);
  if (order) th.dataset.sort = order;
  table.tBodies[0].append(...rows);
}));

// Show only the rows whose column with this title says yes, from the start if checked.
document.querySelectorAll('input[data-only]').forEach(box => {
  const filter = () => {
    const table = document.querySelector('table');
    const column = [...table.rows[0].cells].findIndex(th => th.textContent === box.dataset.only);
    [...table.rows].slice(1).forEach(row => {
      row.hidden = box.checked && row.cells[column].textContent !== 'yes';
    });
  };
  box.addEventListener('change', filter);
  filter();
});

// Download the table before a button as CSV, with the rows as shown.
document.querySelectorAll('button[data-download]').forEach(button => button.addEventListener('click', () => {
  const table = button.parentElement.previousElementSibling;
  const quote = text => /[",\n]/.test(text) ? '"' + text.replaceAll('"', '""') + '"' : text;
  const csv = [...table.rows].filter(row => !row.hidden)
    .map(row => [...row.cells].map(cell => quote(cell.innerText.trim().replace(/\s*\n\s*/g, '; '))).join(',')).join('\n') + '\n';
  const link = document.createElement('a');
  link.href = URL.createObjectURL(new Blob([csv], { type: 'text/csv' }));
  link.download = button.dataset.download;
  link.click();
}));
