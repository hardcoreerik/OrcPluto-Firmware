// Two-output splitter for tapping a signal without disturbing it.
//
// Why this exists: `ad_connect` in the ADI block-design scripts cannot fan one source to two
// sinks. Each call creates or extends an ADI interface net, so re-connecting an already-driven
// pin raises "all ports/pins are already connected". Tapping `adc_data_i0` for the Farrow while
// `rx_fir_decimator` keeps using it therefore needs a real multi-pin net, and the simplest way
// to get one that stays in the `ad_connect` style of the rest of the file is a splitter cell.
//
// The stock path is untouched: `splitter/a` takes the original source, `splitter/b` goes back
// to where the source used to go, `splitter/c` feeds the tap. Direction of `a`/`b` is irrelevant
// - this is pure wiring, and synthesis will optimise it to nothing but fanout.

module farrow_splitter (
    input  wire a,
    output wire b,
    output wire c
);
    assign b = a;
    assign c = a;
endmodule
