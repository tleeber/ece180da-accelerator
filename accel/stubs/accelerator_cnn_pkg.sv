// TEMPORARY: the instructors' files import accelerator_cnn_pkg, but the repo's
// package is named accelerator_pkg. This re-exports it under the other name.
// Delete when the instructors reconcile the names.
package accelerator_cnn_pkg;
    import accelerator_pkg::*;
    export accelerator_pkg::*;
endpackage
