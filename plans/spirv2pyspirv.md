
# implement Spirv to PySpirv

please pull it off in new files in the PySpirv 
but still allows to use the enums etc for op code stuff

or either make spirv opcode part as seperate target so both 
current target and spirv2pyspirv can use them.

later we can make 

# make new Package outside PySpirv called Glsl2PySpirv

i guess using https://github.com/khronosgroup/spirv-cross
to make the glsl example shadertoy into spirv and then PySpirv code from spirv.