requires 'perl', '5.026';
requires 'Text::CSV', '2.00';
recommends 'Text::CSV_XS', '1.40';

on test => sub {
    requires 'HTTP::Daemon', '6.00';
};
