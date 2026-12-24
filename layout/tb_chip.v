// Runs cons64_chip until it halts and prints what it wrote to the console.
// The same bench runs the Verilog source and the netlist of SKY130 cells
// that synthesis or routing produced, so the two can be compared.
`timescale 1ns/1ps

module tb_chip;
    reg clk = 1'b0, rst = 1'b1;
    wire halted, trapped, retire, gc_pause, gc_done, out_valid;
    wire [3:0]  cause;
    wire [7:0]  gc_count;
    wire [63:0] out_data;

    cons64_chip dut (
`ifdef USE_POWER_PINS
        .VPWR(1'b1), .VGND(1'b0),
`endif
        .clk(clk), .rst(rst), .halted(halted), .trapped(trapped), .cause(cause),
        .retire(retire), .gc_pause(gc_pause), .gc_done(gc_done), .gc_count(gc_count),
        .out_valid(out_valid), .out_data(out_data));

    always #10 clk = ~clk;

    integer cycles = 0, instrs = 0, outs = 0;
    initial begin
        repeat (4) @(posedge clk);
        @(negedge clk) rst = 1'b0;
    end
    always @(posedge clk) if (!rst) begin
        cycles <= cycles + 1;
        if (retire === 1'b1) instrs <= instrs + 1;
        if (out_valid === 1'b1) begin
            outs <= outs + 1;
            $display("OUT tag=%0d value=%0d", out_data[63:60], out_data[59:0]);
        end
        if (halted === 1'b1 || trapped === 1'b1 || cycles > 200000) begin
            $display("RESULT halted=%b trapped=%b cause=%0d cycles=%0d instrs=%0d gc=%0d outs=%0d",
                     halted, trapped, cause, cycles, instrs, gc_count, outs);
            $finish;
        end
    end
endmodule
