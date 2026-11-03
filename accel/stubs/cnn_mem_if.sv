// TEMPORARY stand-in for the instructors' cnn_mem_if (not in the course repo yet).
// Signal names and widths are inferred from common/cnn_ext_mem.sv.
// Delete this file when the real one is pushed.
interface cnn_mem_if;
    logic [10:0] img_addr;   logic [7:0]  img_rdata;
    logic [9:0]  wgt_addr;   logic [7:0]  wgt_rdata;
    logic [4:0]  par_addr;   logic [31:0] par_rdata;

    modport accelerator (
        output img_addr, wgt_addr, par_addr,
        input  img_rdata, wgt_rdata, par_rdata
    );
    modport memory (
        input  img_addr, wgt_addr, par_addr,
        output img_rdata, wgt_rdata, par_rdata
    );
endinterface
